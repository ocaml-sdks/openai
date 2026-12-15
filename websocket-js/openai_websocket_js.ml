open Js_of_ocaml

module R = struct
  include Openapi_runtime
  include Openapi_runner
end

let transport msg = R.Error (R.Transport ("Realtime: " ^ msg))

(* What the connection delivers, in order. *)
type item = Message of string | Closed of int

type t = {
  ws : WebSockets.webSocket Js.t;
  items : item Queue.t;
  mutable waiting : unit Lwt.u option;  (** A [receive] that waits. *)
  mutable closing : bool;  (** [close] was called. *)
  mutable ended : bool;  (** The connection's end is read. *)
}

let protocols auth =
  let bearer =
    match (auth : R.auth) with
    | Token k -> Some k
    | Headers l ->
        List.find_map
          (fun (k, v) ->
            let prefix = "Bearer " in
            let n = String.length prefix in
            if
              String.lowercase_ascii k = "authorization"
              && String.length v > n
              && String.sub v 0 n = prefix
            then Some (String.sub v n (String.length v - n))
            else None)
          l
  in
  "realtime"
  ::
  (match bearer with
  | Some k -> [ "openai-insecure-api-key." ^ k ]
  | None -> [])

let wake t =
  match t.waiting with
  | Some u ->
      t.waiting <- None;
      Lwt.wakeup_later u ()
  | None -> ()

let push t item =
  Queue.push item t.items;
  wake t

(* The text of a message: a string, or bytes for a binary message. *)
let message_text (data : Js.Unsafe.any) =
  if Js.typeof data = Js.string "string" then
    Js.to_string (Js.Unsafe.coerce data)
  else
    Typed_array.String.of_arrayBuffer
      (Js.Unsafe.coerce data : Typed_array.arrayBuffer Js.t)

let connect client ~model =
  let config = Openai_lwt.Client.config client in
  let base_url =
    match config.base_url with
    | Some b -> Some b
    | None -> Openai_api.Api.base_url
  in
  let url = Openai_realtime.url ?base_url ~model () in
  (* The environment's constructor, looked up now rather than when this
     module is loaded. *)
  let ctor : Js.Unsafe.any = Js.Unsafe.get Js.Unsafe.global "WebSocket" in
  if Js.typeof ctor <> Js.string "function" then
    Lwt.fail (transport "no WebSocket in this JavaScript environment")
  else
    let protocols =
      Js.array (Array.of_list (List.map Js.string (protocols config.auth)))
    in
    match
      (Js.Unsafe.new_obj ctor
         [| Js.Unsafe.inject (Js.string url); Js.Unsafe.inject protocols |]
        : WebSockets.webSocket Js.t)
    with
    | exception Js_error.Exn e ->
        Lwt.fail (transport (Js.to_string (Js_error.to_error e)##.message))
    | ws ->
        ws##.binaryType := Js.string "arraybuffer";
        let t =
          {
            ws;
            items = Queue.create ();
            waiting = None;
            closing = false;
            ended = false;
          }
        in
        let opened, opener = Lwt.wait () in
        let settle r =
          if Lwt.is_sleeping opened then Lwt.wakeup_later_result opener r
        in
        ws##.onopen :=
          Dom.handler (fun _ ->
              settle (Ok t);
              Js._true);
        (* A failure is followed by a close, which reports it. *)
        ws##.onerror := Dom.handler (fun _ -> Js._true);
        ws##.onclose :=
          Dom.handler (fun (e : _ WebSockets.closeEvent Js.t) ->
              settle
                (Error
                   (transport
                      (Printf.sprintf "the connection failed (code %d)" e##.code)));
              push t (Closed e##.code);
              Js._true);
        ws##.onmessage :=
          Dom.handler (fun (e : _ WebSockets.messageEvent Js.t) ->
              push t (Message (message_text (Js.Unsafe.coerce e)##.data));
              Js._true);
        opened

let ready_open = 1

let send t e =
  if t.closing || t.ended then Lwt.fail (transport "the session is closed")
  else if (Js.Unsafe.coerce t.ws)##.readyState <> ready_open then
    Lwt.fail (transport "the connection is closed")
  else
    match t.ws##send (Js.string (Openai_realtime.encode e)) with
    | () -> Lwt.return ()
    | exception Js_error.Exn e ->
        Lwt.fail (transport (Js.to_string (Js_error.to_error e)##.message))

let close t =
  if t.closing || t.ended then Lwt.return ()
  else (
    t.closing <- true;
    t.ws##close_withCode 1000;
    Lwt.return ())

(* 1006: the connection ended without a close frame. *)
let abnormal = 1006

let rec receive t =
  match Queue.take_opt t.items with
  | Some (Message s) -> (
      match Openai_realtime.decode s with
      | e -> Lwt.return (Some e)
      | exception (R.Error _ as e) -> Lwt.fail e)
  | Some (Closed code) ->
      t.ended <- true;
      if code = abnormal && not t.closing then
        Lwt.fail (transport "the connection ended")
      else Lwt.return None
  | None ->
      if t.ended then Lwt.return None
      else
        let w, u = Lwt.wait () in
        t.waiting <- Some u;
        Lwt.bind w (fun () -> receive t)
