module R = struct
  include Openapi_runtime
  include Openapi_runner
end

let ( let* ) = Lwt.bind
let error name msg = R.Error (R.Transport (name ^ ": " ^ msg))

(* The longest line of the handshake's response that the reader keeps. *)
let max_line = 64 * 1024

(* What websocket's functor reads and writes with: Lwt_io's channels, the
   input with a buffer of its own, which cohttp's parser of the
   handshake's response looks into. *)
module Io = struct
  type 'a t = 'a Lwt.t

  let ( >>= ) = Lwt.bind
  let return = Lwt.return

  type ic = {
    name : string;  (** Of the API, in errors. *)
    ch : Lwt_io.input_channel;
    mutable buf : Bytes.t;
    mutable pos : int;  (** The first byte not read yet. *)
    mutable len : int;  (** The end of what the buffer holds. *)
  }

  type oc = Lwt_io.output_channel
  type conn = unit

  let input ?(name = "Realtime") ch =
    { name; ch; buf = Bytes.create 4096; pos = 0; len = 0 }

  let refill ic =
    if ic.pos > 0 then (
      Bytes.blit ic.buf ic.pos ic.buf 0 (ic.len - ic.pos);
      ic.len <- ic.len - ic.pos;
      ic.pos <- 0);
    let* () =
      if ic.len < Bytes.length ic.buf then Lwt.return ()
      else if ic.len >= max_line then Lwt.fail (error ic.name "a line too long")
      else
        let b = Bytes.create (2 * ic.len) in
        Bytes.blit ic.buf 0 b 0 ic.len;
        ic.buf <- b;
        Lwt.return ()
    in
    let* n =
      Lwt_io.read_into ic.ch ic.buf ic.len (Bytes.length ic.buf - ic.len)
    in
    if n = 0 then Lwt.return `Eof
    else (
      ic.len <- ic.len + n;
      Lwt.return `Ok)

  let with_input_buffer ic ~f =
    let r, used =
      f
        (Bytes.sub_string ic.buf ic.pos (ic.len - ic.pos))
        ~pos:0 ~len:(ic.len - ic.pos)
    in
    ic.pos <- ic.pos + used;
    r

  let rec read_line ic =
    let rec newline i =
      if i >= ic.len then None
      else if Bytes.get ic.buf i = '\n' then Some i
      else newline (i + 1)
    in
    match newline ic.pos with
    | Some i ->
        let stop =
          if i > ic.pos && Bytes.get ic.buf (i - 1) = '\r' then i - 1 else i
        in
        let line = Bytes.sub_string ic.buf ic.pos (stop - ic.pos) in
        ic.pos <- i + 1;
        Lwt.return (Some line)
    | None -> (
        let* r = refill ic in
        match r with
        | `Ok -> read_line ic
        | `Eof when ic.len > ic.pos ->
            let line = Bytes.sub_string ic.buf ic.pos (ic.len - ic.pos) in
            ic.pos <- ic.len;
            Lwt.return (Some line)
        | `Eof -> Lwt.return None)

  let rec read ic n =
    if ic.len > ic.pos then (
      let k = min n (ic.len - ic.pos) in
      let s = Bytes.sub_string ic.buf ic.pos k in
      ic.pos <- ic.pos + k;
      Lwt.return s)
    else if n >= Bytes.length ic.buf then Lwt_io.read ~count:n ic.ch
    else
      let* r = refill ic in
      match r with `Eof -> Lwt.return "" | `Ok -> read ic n

  let write oc s = Lwt_io.write oc s
  let flush oc = Lwt_io.flush oc
end

module Ws = Websocket.Make (Io)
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
  ic : Io.ic;
  oc : Lwt_io.output_channel;
  write : Lwt_mutex.t;  (** A frame and its flush, whole. *)
  max_message : int;
  codec : ('c, 's) codec;
  mutable closing : bool;  (** Our close frame is sent. *)
  mutable closed : bool;  (** The server's close frame is read. *)
  mutable ended : bool;  (** The server's last event is read. *)
  mutable close_code : int option;  (** Of the server's close frame. *)
  mutable shut : bool;  (** The channels are closed. *)
  mutable reading : bool;  (** A [receive] waits for a frame. *)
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

(* Mirage_crypto_rng.generate raises when no generator is set: the
   handshake's key and the masks of the frames come from it. *)
let seed_rng () =
  match Mirage_crypto_rng.generate 1 with
  | _ -> ()
  | exception _ -> Mirage_crypto_rng_unix.use_default ()

(* A write to a connection that the server closed raises SIGPIPE, which
   ends the program unless it is handled: ignore it, as Eio does, unless
   the program handles it already. *)
let ignore_sigpipe () =
  if not Sys.win32 then
    match Sys.signal Sys.sigpipe Sys.Signal_ignore with
    | Sys.Signal_default -> ()
    | previous -> Sys.set_signal Sys.sigpipe previous

let random n = Mirage_crypto_rng.generate n
let mode = Ws.Client random

(* The connection's failures, as the runners report them. *)
let io name f =
  Lwt.catch f (function
    | Unix.Unix_error (e, fn, _) ->
        Lwt.fail
          (error name (Printf.sprintf "%s: %s" fn (Unix.error_message e)))
    | ( End_of_file | Lwt_io.Channel_closed _ | Tls_lwt.Tls_alert _
      | Tls_lwt.Tls_failure _ ) as e ->
        Lwt.fail (error name (Printexc.to_string e))
    | Websocket.Protocol_error msg -> Lwt.fail (error name msg)
    | e -> Lwt.fail e)

let quietly f = Lwt.catch f (fun _ -> Lwt.return ())

let shutdown t =
  if t.shut then Lwt.return ()
  else (
    t.shut <- true;
    let* () = quietly (fun () -> Lwt_io.close t.oc) in
    quietly (fun () -> Lwt_io.close t.ic.ch))

let write_frame t frame =
  let b = Buffer.create (String.length frame.Frame.content + 14) in
  Ws.write_frame_to_buf ~mode b frame;
  Lwt_mutex.with_lock t.write (fun () ->
      if t.shut then Lwt.fail (transport t "the connection is closed")
      else
        Lwt.catch
          (fun () ->
            io t.codec.name (fun () ->
                let* () = Lwt_io.write t.oc (Buffer.contents b) in
                Lwt_io.flush t.oc))
          (fun e ->
            (* The connection is broken: release it. *)
            let* () = shutdown t in
            Lwt.fail e))

(* A refused session: the API's error, as for any other request, from the
   response's status, headers and body. *)
let refused name ~status ~headers body =
  let op = R.make ~meth:`GET ~path:"/" ~response:(R.Json Jsont.ignore) () in
  match R.Retry.decode ~headers op ~status body with
  | `Error (e, _) -> R.Error e
  | `Ok () -> error name (Printf.sprintf "the server answered %d" status)

let rec read_body ic n acc =
  if n <= 0 then Lwt.return (String.concat "" (List.rev acc))
  else
    let* s = Io.read ic n in
    if s = "" then Lwt.return (String.concat "" (List.rev acc))
    else read_body ic (n - String.length s) (s :: acc)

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
  let* () = Lwt_io.write oc (String.concat "" request) in
  let* () = Lwt_io.flush oc in
  let* response = Ws.Response.read ic in
  match response with
  | `Eof -> Lwt.fail (transport "the connection closed during the handshake")
  | `Invalid reason -> Lwt.fail (transport ("invalid handshake: " ^ reason))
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
            Lwt.fail (transport "the server's Sec-WebSocket-Accept is wrong")
          else Lwt.return ()
      | _ ->
          let* body =
            match Option.bind (header "content-length") int_of_string_opt with
            | Some n when n >= 0 ->
                Lwt.catch
                  (fun () -> read_body ic (min n R.max_error_body) [])
                  (fun _ -> Lwt.return "")
            | _ -> Lwt.return ""
          in
          Lwt.fail
            (refused name ~status
               ~headers:(Cohttp.Header.to_list rheaders)
               body))

let default_max_message = 16 * 1024 * 1024

let open_channels codec ?(max_message = default_max_message) ?(headers = [])
    ~host ~target (ic, oc) =
  seed_rng ();
  ignore_sigpipe ();
  let t =
    {
      ic = Io.input ~name:codec.name ic;
      oc;
      write = Lwt_mutex.create ();
      max_message;
      codec;
      closing = false;
      closed = false;
      ended = false;
      close_code = None;
      shut = false;
      reading = false;
    }
  in
  Lwt.catch
    (fun () ->
      let* () =
        io codec.name (fun () ->
            handshake codec.name t.ic oc ~host ~target ~headers)
      in
      Lwt.return t)
    (fun e ->
      let* () = shutdown t in
      Lwt.fail e)

let of_channels ?max_message ?headers ~host ~target channels =
  open_channels realtime ?max_message ?headers ~host ~target channels

let send t e =
  if t.closing then Lwt.fail (transport t "the session is closed")
  else write_frame t (Frame.create ~opcode:Text ~content:(t.codec.encode e) ())

(* The server closed the session: answer with the same code, unless we
   closed it first, then close the connection. *)
let closed t (frame : Frame.t) =
  t.closed <- true;
  if String.length frame.content >= 2 then
    t.close_code <-
      Some ((Char.code frame.content.[0] lsl 8) lor Char.code frame.content.[1]);
  let* () =
    if t.closing then Lwt.return ()
    else (
      t.closing <- true;
      let code =
        if String.length frame.content >= 2 then String.sub frame.content 0 2
        else ""
      in
      Lwt.catch
        (fun () -> write_frame t (Frame.create ~opcode:Close ~content:code ()))
        (function R.Error _ -> Lwt.return () | e -> Lwt.fail e))
  in
  shutdown t

let close_code t = t.close_code

let receive t =
  (* A message may come in several frames, between which come pings. *)
  let rec next message =
    let* frame =
      Lwt.catch
        (fun () ->
          t.reading <- true;
          let* f =
            io t.codec.name (fun () ->
                Ws.make_read_frame ~max_len:t.max_message ~mode t.ic t.oc ())
          in
          t.reading <- false;
          Lwt.return (Some f))
        (fun e ->
          t.reading <- false;
          (* The connection is over: release it. *)
          let* () = shutdown t in
          match e with
          (* It ends after we closed the session, or after the server's
             last event. *)
          | R.Error _ when t.closing || t.ended -> Lwt.return None
          | e -> Lwt.fail e)
    in
    match frame with
    | None -> Lwt.return None
    | Some frame -> (
        match (frame.opcode, message) with
        | Ping, _ ->
            let* () =
              write_frame t
                (Frame.create ~opcode:Pong ~content:frame.content ())
            in
            next message
        | Pong, _ -> next message
        | Close, _ ->
            let* () = closed t frame in
            Lwt.return None
        | (Text | Binary), None -> piece (Buffer.create 256) frame
        | Continuation, Some b -> piece b frame
        | (Text | Binary), Some _ ->
            Lwt.fail
              (transport t "a new message before the end of the last one")
        | Continuation, None ->
            Lwt.fail (transport t "a continuation of nothing")
        | (Ctrl _ | Nonctrl _), _ -> Lwt.fail (transport t "a reserved opcode"))
  and piece b (frame : Frame.t) =
    if Buffer.length b + String.length frame.content > t.max_message then
      Lwt.fail (transport t "a message longer than max_message")
    else (
      Buffer.add_string b frame.content;
      if frame.final then (
        let e = t.codec.decode (Buffer.contents b) in
        if t.codec.last e then t.ended <- true;
        Lwt.return (Some e))
      else next (Some b))
  in
  if t.closed || t.shut then Lwt.return None else next None

(* How long [close] waits for the server's close frame. *)
let close_timeout = 5.

let close t =
  if t.closing then Lwt.return ()
  else (
    t.closing <- true;
    let* () =
      if t.closed then Lwt.return ()
      else
        Lwt.catch
          (fun () -> write_frame t (Frame.close 1000))
          (function
            (* The server may end the connection after its last event. *)
            | R.Error _ when t.ended -> Lwt.return ()
            | e -> Lwt.fail e)
    in
    if t.reading then
      (* The [receive] that waits reads the server's answer, and releases
         the connection. *)
      Lwt.return ()
    else
      (* Wait a little for the server's answer, then release the
         connection. *)
      let rec drain () =
        let* e = receive t in
        match e with None -> Lwt.return () | Some _ -> drain ()
      in
      let* () =
        Lwt.catch
          (fun () -> Lwt_unix.with_timeout close_timeout drain)
          (fun _ -> Lwt.return ())
      in
      shutdown t)

(* A connection to the first address that answers. *)
let connect_tcp name host port =
  let* addrs =
    Lwt_unix.getaddrinfo host (string_of_int port)
      [ Unix.AI_SOCKTYPE Unix.SOCK_STREAM ]
  in
  let rec first last = function
    | [] -> (
        match last with
        | Some e -> Lwt.fail e
        | None -> Lwt.fail (error name ("no address for " ^ host)))
    | (a : Unix.addr_info) :: rest ->
        let fd =
          Lwt_unix.socket ~cloexec:true a.ai_family a.ai_socktype a.ai_protocol
        in
        Lwt.catch
          (fun () ->
            let* () = Lwt_unix.connect fd a.ai_addr in
            Lwt.return fd)
          (fun e ->
            let* () = quietly (fun () -> Lwt_unix.close fd) in
            first (Some e) rest)
  in
  first None addrs

let tls_config ?authenticator host =
  let ( let+ ) r f = Result.bind r f in
  let+ authenticator =
    match authenticator with
    | Some a -> Ok a
    | None ->
        Result.map_error
          (fun (`Msg m) -> "CA certificates: " ^ m)
          (Ca_certs.authenticator ())
  in
  let+ tls =
    Result.map_error
      (fun (`Msg m) -> "TLS: " ^ m)
      (Tls.Config.client ~authenticator ())
  in
  let+ name =
    Result.map_error
      (fun (`Msg m) -> "TLS: " ^ m)
      (Result.bind (Domain_name.of_string host) Domain_name.host)
  in
  Ok (tls, name)

(* A session at the URL that [url] gives from the client's base URL. *)
let open_url codec ?authenticator ?max_message client url =
  seed_rng ();
  ignore_sigpipe ();
  let config = Openai_lwt.Client.config client in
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
    | None -> invalid_arg ("Openai_websocket_lwt: no host in " ^ url)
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
    @ Openai_lwt.Client.headers client
    @
    match config.user_agent with
    | Some ua -> [ ("User-Agent", ua) ]
    | None -> []
  in
  let* channels =
    io codec.name (fun () ->
        let* tls =
          if not secure then Lwt.return None
          else
            match tls_config ?authenticator host with
            | Ok c -> Lwt.return (Some c)
            | Error m -> Lwt.fail (error codec.name m)
        in
        let* fd = connect_tcp codec.name host port in
        match tls with
        | None ->
            Lwt.return
              ( Lwt_io.of_fd ~mode:Lwt_io.Input fd,
                (* The input's close closes the socket. *)
                Lwt_io.of_fd ~close:Lwt.return ~mode:Lwt_io.Output fd )
        | Some (tls, name) ->
            let* session =
              Lwt.catch
                (fun () -> Tls_lwt.Unix.client_of_fd tls ~host:name fd)
                (fun e ->
                  let* () = quietly (fun () -> Lwt_unix.close fd) in
                  Lwt.fail e)
            in
            Lwt.return (Tls_lwt.of_t session))
  in
  open_channels codec ?max_message ~headers ~host:host_header ~target channels

let connect ?authenticator ?max_message client ~model =
  open_url realtime ?authenticator ?max_message client (fun base_url ->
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

  let connect ?authenticator ?max_message client =
    open_url primary ?authenticator ?max_message client (fun base_url ->
        L.Primary.url ?base_url ())

  let attach ?authenticator ?max_message ?graceful_close client ~session_id =
    open_url sideband ?authenticator ?max_message client (fun base_url ->
        L.Sideband.url ?base_url ?graceful_close ~session_id ())

  let fork ?authenticator ?max_message client ~session_id =
    open_url fork_codec ?authenticator ?max_message client (fun base_url ->
        L.Fork.url ?base_url ~session_id ())

  let of_channels ?max_message ?headers ~host ~target channels =
    open_channels primary ?max_message ?headers ~host ~target channels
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

  let connect ?authenticator ?max_message client =
    open_url codec ?authenticator ?max_message client (fun base_url ->
        W.url ?base_url ())

  let of_channels ?max_message ?headers ~host ~target channels =
    open_channels codec ?max_message ?headers ~host ~target channels
end

module Private = struct
  module Io = Io
end
