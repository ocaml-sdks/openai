module R = struct
  include Openapi_runtime
  include Openapi_runner
end

module Ws = Navette_ws.Client.Make (Httpc_eio)

let error name msg = R.Error (R.Transport (name ^ ": " ^ msg))

(* What a WebSocket API's events are: their text, and the event after
   which the server ends the session. *)
type ('c, 's) codec = {
  name : string;  (** Of the API, in errors. *)
  encode : 'c -> string;
  decode : string -> 's;
  last : 's -> bool;
}

type ('c, 's) session = {
  ws : Ws.t;
  http : Httpc_eio.t;  (** The session's own, closed with it. *)
  codec : ('c, 's) codec;
  mutable closing : bool;  (** Our close frame is sent. *)
  mutable ended : bool;  (** The server's last event is read. *)
  mutable finished : bool;  (** The connection is released. *)
  mutable reading : bool;  (** A [receive] waits for a message. *)
}

type t = (Openai_realtime.client_event, Openai_realtime.server_event) session

let realtime =
  {
    name = "Realtime";
    encode = Openai_realtime.encode;
    decode = Openai_realtime.decode;
    last = (fun _ -> false);
  }

let transport t msg = error t.codec.name msg
let ws_error t e = transport t (Ws.error_to_string e)

let finish t =
  if not t.finished then (
    t.finished <- true;
    Ws.abort t.ws;
    Httpc_eio.close t.http)

let send t e =
  if t.closing || t.finished then raise (transport t "the session is closed")
  else
    match Ws.send_text t.ws (t.codec.encode e) with
    | Ok () -> ()
    | Error e ->
        (* The connection is broken: release it. *)
        finish t;
        raise (ws_error t e)

let receive t =
  if t.finished then None
  else (
    t.reading <- true;
    let r =
      Fun.protect
        ~finally:(fun () -> t.reading <- false)
        (fun () -> Ws.receive t.ws)
    in
    match r with
    | Ok (Some (Text m | Binary m)) ->
        let e = t.codec.decode m in
        if t.codec.last e then t.ended <- true;
        Some e
    | Ok None ->
        finish t;
        None
    (* The connection ends after we closed the session, or after the
       server's last event. *)
    | Error _ when t.closing || t.ended ->
        finish t;
        None
    | Error e ->
        finish t;
        raise (ws_error t e))

let close t =
  if t.closing then ()
  else (
    t.closing <- true;
    if t.finished then (
      if not t.ended then raise (transport t "the connection is closed"))
    else
      let r = Ws.close ~code:Navette_ws.Close_code.normal t.ws in
      (* A [receive] that waits reads the server's answer, and releases
         the connection. *)
      if not t.reading then finish t;
      match r with
      | Ok () -> ()
      | Error _ when t.ended -> ()
      | Error e -> raise (ws_error t e))

let close_code t = Ws.close_code t.ws

(* A refused session: the API's error, as for any other request, from the
   response's status, headers and body. *)
let refused name (resp : Httpc_eio.response) =
  (* Its beginning, if it is longer. *)
  let body =
    match Httpc_eio.Body.to_string_prefix ~max:R.max_error_body resp.body with
    | Ok (b, _) -> b
    | Error _ -> ""
  in
  let op = R.make ~meth:`GET ~path:"/" ~response:(R.Json Jsont.ignore) () in
  match R.Retry.decode ~headers:resp.headers op ~status:resp.status body with
  | `Error (e, _) -> raise (R.Error e)
  | `Ok () ->
      raise (error name (Printf.sprintf "the server answered %d" resp.status))

(* The URL with http's schemes, as the runners check them. *)
let as_http url =
  let replace prefix by =
    if String.starts_with ~prefix url then
      Some
        (by
        ^ String.sub url (String.length prefix)
            (String.length url - String.length prefix))
    else None
  in
  match replace "ws://" "http://" with
  | Some u -> u
  | None -> Option.value (replace "wss://" "https://") ~default:url

(* A session at the URL that [url] gives from the client's base URL. *)
let open_url codec ~sw ~net ~clock ?authenticator ?max_message client url =
  let config = Openai_eio.Client.config client in
  let base_url =
    match config.base_url with
    | Some b -> Some b
    | None -> Openai_api.Api.base_url
  in
  let url = url base_url in
  match R.cleartext_refusal ~allow_http:config.allow_http (as_http url) with
  | Some e -> raise (R.Error e)
  | None -> (
      let headers =
        Openai_realtime.headers config.auth
        @ Openai_eio.Client.headers client
        @
        match config.user_agent with
        | Some ua -> [ ("User-Agent", ua) ]
        | None -> []
      in
      let http =
        Httpc_eio.create
          ?tls:(Option.map (fun a -> Httpc.Client.Ocaml_tls a) authenticator)
          ~sw ~net ~clock ()
      in
      let ws_config =
        match max_message with
        | Some max_message -> { Navette_ws.default_config with max_message }
        | None -> Navette_ws.default_config
      in
      match Ws.connect http ~headers ~config:ws_config url with
      | Ok (`Connected ws) ->
          {
            ws;
            http;
            codec;
            closing = false;
            ended = false;
            finished = false;
            reading = false;
          }
      | Ok (`Rejected resp) ->
          Fun.protect
            ~finally:(fun () -> Httpc_eio.close http)
            (fun () -> refused codec.name resp)
      | Error e ->
          Httpc_eio.close http;
          raise (error codec.name (Ws.error_to_string e)))

let connect ~sw ~net ~clock ?authenticator ?max_message client ~model =
  open_url realtime ~sw ~net ~clock ?authenticator ?max_message client
    (fun base_url -> Openai_realtime.url ?base_url ~model ())

module Live = struct
  module L = Openai_live

  type primary = (L.Primary.client_event, L.Primary.server_event) session
  type sideband = (L.Sideband.client_event, L.Sideband.server_event) session
  type fork = (L.Fork.client_event, L.Fork.server_event) session

  let primary =
    {
      name = "Live";
      encode = L.Primary.encode;
      decode = L.Primary.decode;
      last = (function Session_closed _ -> true | _ -> false);
    }

  let sideband =
    {
      name = "Live";
      encode = L.Sideband.encode;
      decode = L.Sideband.decode;
      last = (function Session_closed _ -> true | _ -> false);
    }

  let fork_codec = { primary with encode = L.Fork.encode }

  let connect ~sw ~net ~clock ?authenticator ?max_message client =
    open_url primary ~sw ~net ~clock ?authenticator ?max_message client
      (fun base_url -> L.Primary.url ?base_url ())

  let attach ~sw ~net ~clock ?authenticator ?max_message ?graceful_close client
      ~session_id =
    open_url sideband ~sw ~net ~clock ?authenticator ?max_message client
      (fun base_url -> L.Sideband.url ?base_url ?graceful_close ~session_id ())

  let fork ~sw ~net ~clock ?authenticator ?max_message client ~session_id =
    open_url fork_codec ~sw ~net ~clock ?authenticator ?max_message client
      (fun base_url -> L.Fork.url ?base_url ~session_id ())
end

module Responses = struct
  module W = Openai_responses_ws

  type t = (W.client_event, W.server_event) session

  let codec =
    {
      name = "Responses";
      encode = W.encode;
      decode = W.decode;
      last = (fun _ -> false);
    }

  let connect ~sw ~net ~clock ?authenticator ?max_message client =
    open_url codec ~sw ~net ~clock ?authenticator ?max_message client
      (fun base_url -> W.url ?base_url ())
end
