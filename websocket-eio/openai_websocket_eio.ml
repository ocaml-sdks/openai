module R = struct
  include Openapi_runtime
  include Openapi_runner
end

module Ws = Websocket.Make (Cohttp_eio.Private.IO)
module Frame = Websocket.Frame

(* What a WebSocket API's events are: their text, and the event after
   which the server ends the session. *)
type ('c, 's) codec = {
  name : string;  (** Of the API, in errors. *)
  encode : 'c -> string;
  decode : string -> 's;
  last : 's -> bool;
}

type ('c, 's) session = {
  ic : Eio.Buf_read.t;
  oc : Eio.Buf_write.t;
  write : Eio.Mutex.t;  (** A frame and its flush, whole. *)
  max_message : int;
  stop : unit Eio.Promise.u;  (** Ends the writer's fiber. *)
  codec : ('c, 's) codec;
  mutable closing : bool;  (** Our close frame is sent. *)
  mutable closed : bool;  (** The server's close frame is read. *)
  mutable ended : bool;  (** The server's last event is read. *)
  mutable close_code : int option;  (** Of the server's close frame. *)
  mutable broken : bool;  (** A read failed: the connection is over. *)
}

type t = (Openai_realtime.client_event, Openai_realtime.server_event) session

let realtime =
  {
    name = "Realtime";
    encode = Openai_realtime.encode;
    decode = Openai_realtime.decode;
    last = (fun _ -> false);
  }

let error name msg = R.Error (R.Transport (name ^ ": " ^ msg))
let transport t msg = error t.codec.name msg

(* Mirage_crypto_rng.generate raises when no generator is set: the
   handshake's key and the masks of the frames come from it. *)
let seed_rng () =
  match Mirage_crypto_rng.generate 1 with
  | _ -> ()
  | exception _ -> Mirage_crypto_rng_unix.use_default ()

let random n = Mirage_crypto_rng.generate n
let mode = Ws.Client random

(* The connection's failures, as the runners report them. *)
let io name f =
  try f () with
  | (Eio.Io _ | End_of_file | Tls_eio.Tls_alert _ | Tls_eio.Tls_failure _) as e
    ->
      raise (error name (Printexc.to_string e))
  | Websocket.Protocol_error msg -> raise (error name msg)

(* A write after the connection broke: the writer's fiber has ended, so
   the writer is closed, or its flushes aborted. *)
let write_frame t frame =
  let b = Buffer.create (String.length frame.Frame.content + 14) in
  Ws.write_frame_to_buf ~mode b frame;
  Eio.Mutex.use_ro t.write (fun () ->
      (* After a failed read, a write could still go to the socket's
         buffer on some systems, and fail on others. *)
      if t.broken || Eio.Buf_write.is_closed t.oc then
        raise (transport t "the connection is closed");
      io t.codec.name (fun () ->
          try
            Eio.Buf_write.string t.oc (Buffer.contents b);
            Eio.Buf_write.flush t.oc
          with Eio.Buf_write.Flush_aborted | Failure _ ->
            raise (transport t "the connection is closed")))

(* A refused session: the API's error, as for any other request, from the
   response's status, headers and body. *)
let refused name ~status ~headers body =
  let op = R.make ~meth:`GET ~path:"/" ~response:(R.Json Jsont.ignore) () in
  match R.Retry.decode ~headers op ~status body with
  | `Error (e, _) -> R.Error e
  | `Ok () -> error name (Printf.sprintf "the server answered %d" status)

let handshake name ic oc ~host ~target ~headers =
  let transport = error name in
  let key = Base64.encode_string (random 16) in
  let request =
    Printf.sprintf "GET %s HTTP/1.1\r\n" target
    :: Printf.sprintf "Host: %s\r\n" host
    :: "Upgrade: websocket\r\n" :: "Connection: Upgrade\r\n"
    :: Printf.sprintf "Sec-WebSocket-Key: %s\r\n" key
    :: "Sec-WebSocket-Version: 13\r\n"
    :: List.map (fun (k, v) -> Printf.sprintf "%s: %s\r\n" k v) headers
    @ [ "\r\n" ]
  in
  Eio.Buf_write.string oc (String.concat "" request);
  Eio.Buf_write.flush oc;
  match Ws.Response.read ic with
  | `Eof -> raise (transport "the connection closed during the handshake")
  | `Invalid reason -> raise (transport ("invalid handshake: " ^ reason))
  | `Ok response -> (
      let status =
        Cohttp.Code.code_of_status (Cohttp.Response.status response)
      in
      let rheaders = Cohttp.Response.headers response in
      let header name = Cohttp.Header.get rheaders name in
      match status with
      | 101 ->
          let accept =
            Websocket.b64_encoded_sha1sum (key ^ Websocket.websocket_uuid)
          in
          if header "sec-websocket-accept" <> Some accept then
            raise (transport "the server's Sec-WebSocket-Accept is wrong")
      | _ ->
          let body =
            match Option.bind (header "content-length") int_of_string_opt with
            | Some n when n >= 0 -> (
                try Eio.Buf_read.take (min n R.max_error_body) ic
                with End_of_file -> "")
            | _ -> ""
          in
          raise
            (refused name ~status
               ~headers:(Cohttp.Header.to_list rheaders)
               body))

let default_max_message = 16 * 1024 * 1024

let open_flow codec ~sw ?(max_message = default_max_message) ?(headers = [])
    ~host ~target flow =
  seed_rng ();
  let flow = (flow :> [ `Flow | `R | `W ] Eio.Resource.t) in
  let ic = Eio.Buf_read.of_flow ~max_size:(max_message + 16) flow in
  (* The writer sends what is written in a fiber of its own, until [stop]. *)
  let writer, set_writer = Eio.Promise.create () in
  let stopped, stop = Eio.Promise.create () in
  Eio.Fiber.fork_daemon ~sw (fun () ->
      (* A failed write ends it: the writes that follow then fail
         ([write_frame]). Its failure is not the switch's. *)
      (try
         Eio.Buf_write.with_flow flow (fun oc ->
             Eio.Promise.resolve set_writer oc;
             Eio.Promise.await stopped)
       with
      | Eio.Cancel.Cancelled _ as e -> raise e
      | _ -> ());
      `Stop_daemon);
  let oc = Eio.Promise.await writer in
  io codec.name (fun () -> handshake codec.name ic oc ~host ~target ~headers);
  {
    ic;
    oc;
    write = Eio.Mutex.create ();
    max_message;
    stop;
    codec;
    closing = false;
    closed = false;
    ended = false;
    close_code = None;
    broken = false;
  }

let of_flow ~sw ?max_message ?headers ~host ~target flow =
  open_flow realtime ~sw ?max_message ?headers ~host ~target flow

let send t e =
  if t.closing then raise (transport t "the session is closed");
  write_frame t (Frame.create ~opcode:Text ~content:(t.codec.encode e) ())

let close t =
  if not t.closing then (
    t.closing <- true;
    if not t.closed then
      try write_frame t (Frame.close 1000)
      with R.Error _ when t.ended ->
        (* The server may end the connection after its last event. *)
        Eio.Promise.try_resolve t.stop () |> ignore)

(* The server closed the session: answer with the same code, unless we
   closed it first, and stop writing. *)
let closed t (frame : Frame.t) =
  t.closed <- true;
  if String.length frame.content >= 2 then
    t.close_code <-
      Some ((Char.code frame.content.[0] lsl 8) lor Char.code frame.content.[1]);
  if not t.closing then (
    t.closing <- true;
    let code =
      if String.length frame.content >= 2 then String.sub frame.content 0 2
      else ""
    in
    try write_frame t (Frame.create ~opcode:Close ~content:code ())
    with R.Error _ -> ());
  Eio.Promise.try_resolve t.stop () |> ignore

let close_code t = t.close_code

let receive t =
  (* A message may come in several frames, between which come pings. *)
  let rec next message =
    match
      io t.codec.name (fun () ->
          (* The reader writes a close frame when the server breaks the
             protocol: the writer may be closed by then. *)
          try Ws.make_read_frame ~max_len:t.max_message ~mode t.ic t.oc ()
          with Failure _ when Eio.Buf_write.is_closed t.oc ->
            raise (transport t "the connection is closed"))
    with
    (* The connection ends after we closed the session, or after the
       server's last event. *)
    | exception R.Error _ when t.closing || t.ended ->
        Eio.Promise.try_resolve t.stop () |> ignore;
        None
    | exception (R.Error _ as e) ->
        t.broken <- true;
        Eio.Promise.try_resolve t.stop () |> ignore;
        raise e
    | frame -> (
        match (frame.opcode, message) with
        | Ping, _ ->
            write_frame t (Frame.create ~opcode:Pong ~content:frame.content ());
            next message
        | Pong, _ -> next message
        | Close, _ ->
            closed t frame;
            None
        | (Text | Binary), None -> piece (Buffer.create 256) frame
        | Continuation, Some b -> piece b frame
        | (Text | Binary), Some _ ->
            raise (transport t "a new message before the end of the last one")
        | Continuation, None -> raise (transport t "a continuation of nothing")
        | (Ctrl _ | Nonctrl _), _ -> raise (transport t "a reserved opcode"))
  and piece b (frame : Frame.t) =
    if Buffer.length b + String.length frame.content > t.max_message then
      raise (transport t "a message longer than max_message");
    Buffer.add_string b frame.content;
    if frame.final then (
      let e = t.codec.decode (Buffer.contents b) in
      if t.codec.last e then t.ended <- true;
      Some e)
    else next (Some b)
  in
  if t.closed then None else next None

(* A session at the URL that [url] gives from the client's base URL. *)
let open_url codec ~sw ~net ?authenticator ?max_message client url =
  let transport = error codec.name in
  seed_rng ();
  let config = Openai_eio.Client.config client in
  let base_url =
    match config.base_url with
    | Some b -> Some b
    | None -> Openai_api.Api.base_url
  in
  let url = url base_url in
  let uri = Uri.of_string url in
  let secure = Uri.scheme uri = Some "wss" in
  let host =
    match Uri.host uri with
    | Some h -> h
    | None -> invalid_arg ("Openai_websocket_eio: no host in " ^ url)
  in
  let port =
    match Uri.port uri with Some p -> p | None -> if secure then 443 else 80
  in
  (* The path and query as [url] wrote them, which Uri would encode its own
     way. *)
  let target =
    let after_scheme = String.index url ':' + 3 in
    match String.index_from_opt url after_scheme '/' with
    | Some i -> String.sub url i (String.length url - i)
    | None -> "/"
  in
  let host_header =
    if port = if secure then 443 else 80 then host
    else Printf.sprintf "%s:%d" host port
  in
  let headers =
    Openai_realtime.headers config.auth
    @ Openai_eio.Client.headers client
    @
    match config.user_agent with
    | Some ua -> [ ("User-Agent", ua) ]
    | None -> []
  in
  let raw =
    io codec.name (fun () ->
        match
          Eio.Net.getaddrinfo_stream ~service:(string_of_int port) net host
        with
        | [] -> raise (transport ("no address for " ^ host))
        | addrs ->
            let rec first = function
              | [ a ] -> Eio.Net.connect ~sw net a
              | a :: rest -> (
                  try Eio.Net.connect ~sw net a with Eio.Io _ -> first rest)
              | [] -> assert false
            in
            first addrs)
  in
  let flow =
    if not secure then (raw :> [ `Flow | `R | `W ] Eio.Resource.t)
    else
      let authenticator =
        match authenticator with
        | Some a -> a
        | None -> (
            match Ca_certs.authenticator () with
            | Ok a -> a
            | Error (`Msg m) -> raise (transport ("CA certificates: " ^ m)))
      in
      let tls =
        match Tls.Config.client ~authenticator () with
        | Ok c -> c
        | Error (`Msg m) -> raise (transport ("TLS: " ^ m))
      in
      let name =
        match Result.bind (Domain_name.of_string host) Domain_name.host with
        | Ok h -> h
        | Error (`Msg m) -> raise (transport ("TLS: " ^ m))
      in
      (io codec.name (fun () -> Tls_eio.client_of_flow tls ~host:name raw)
        :> [ `Flow | `R | `W ] Eio.Resource.t)
  in
  open_flow codec ~sw ?max_message ~headers ~host:host_header ~target flow

let connect ~sw ~net ?authenticator ?max_message client ~model =
  open_url realtime ~sw ~net ?authenticator ?max_message client (fun base_url ->
      Openai_realtime.url ?base_url ~model ())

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

  let connect ~sw ~net ?authenticator ?max_message client =
    open_url primary ~sw ~net ?authenticator ?max_message client
      (fun base_url -> L.Primary.url ?base_url ())

  let attach ~sw ~net ?authenticator ?max_message ?graceful_close client
      ~session_id =
    open_url sideband ~sw ~net ?authenticator ?max_message client
      (fun base_url -> L.Sideband.url ?base_url ?graceful_close ~session_id ())

  let fork ~sw ~net ?authenticator ?max_message client ~session_id =
    open_url fork_codec ~sw ~net ?authenticator ?max_message client
      (fun base_url -> L.Fork.url ?base_url ~session_id ())

  let of_flow ~sw ?max_message ?headers ~host ~target flow =
    open_flow primary ~sw ?max_message ?headers ~host ~target flow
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

  let connect ~sw ~net ?authenticator ?max_message client =
    open_url codec ~sw ~net ?authenticator ?max_message client (fun base_url ->
        W.url ?base_url ())

  let of_flow ~sw ?max_message ?headers ~host ~target flow =
    open_flow codec ~sw ?max_message ?headers ~host ~target flow
end
