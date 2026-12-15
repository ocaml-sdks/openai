module R = struct
  include Openapi_runtime
  include Openapi_runner
end

let ( let* ) = Lwt.bind
let transport msg = R.Error (R.Transport ("Realtime: " ^ msg))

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
    ch : Lwt_io.input_channel;
    mutable buf : Bytes.t;
    mutable pos : int;  (** The first byte not read yet. *)
    mutable len : int;  (** The end of what the buffer holds. *)
  }

  type oc = Lwt_io.output_channel
  type conn = unit

  let input ch = { ch; buf = Bytes.create 4096; pos = 0; len = 0 }

  let refill ic =
    if ic.pos > 0 then (
      Bytes.blit ic.buf ic.pos ic.buf 0 (ic.len - ic.pos);
      ic.len <- ic.len - ic.pos;
      ic.pos <- 0);
    let* () =
      if ic.len < Bytes.length ic.buf then Lwt.return ()
      else if ic.len >= max_line then Lwt.fail (transport "a line too long")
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

type t = {
  ic : Io.ic;
  oc : Lwt_io.output_channel;
  write : Lwt_mutex.t;  (** A frame and its flush, whole. *)
  max_message : int;
  mutable closing : bool;  (** Our close frame is sent. *)
  mutable closed : bool;  (** The server's close frame is read. *)
  mutable shut : bool;  (** The channels are closed. *)
  mutable reading : bool;  (** A [receive] waits for a frame. *)
}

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
let io f =
  Lwt.catch f (function
    | Unix.Unix_error (e, fn, _) ->
        Lwt.fail (transport (Printf.sprintf "%s: %s" fn (Unix.error_message e)))
    | ( End_of_file | Lwt_io.Channel_closed _ | Tls_lwt.Tls_alert _
      | Tls_lwt.Tls_failure _ ) as e ->
        Lwt.fail (transport (Printexc.to_string e))
    | Websocket.Protocol_error msg -> Lwt.fail (transport msg)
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
      if t.shut then Lwt.fail (transport "the connection is closed")
      else
        Lwt.catch
          (fun () ->
            io (fun () ->
                let* () = Lwt_io.write t.oc (Buffer.contents b) in
                Lwt_io.flush t.oc))
          (fun e ->
            (* The connection is broken: release it. *)
            let* () = shutdown t in
            Lwt.fail e))

(* A refused session: the API's error, as for any other request, from the
   response's status, headers and body. *)
let refused ~status ~headers body =
  let op =
    R.make ~meth:`GET ~path:"/realtime" ~response:(R.Json Jsont.ignore) ()
  in
  match R.Retry.decode ~headers op ~status body with
  | `Error (e, _) -> R.Error e
  | `Ok () -> transport (Printf.sprintf "the server answered %d" status)

let rec read_body ic n acc =
  if n <= 0 then Lwt.return (String.concat "" (List.rev acc))
  else
    let* s = Io.read ic n in
    if s = "" then Lwt.return (String.concat "" (List.rev acc))
    else read_body ic (n - String.length s) (s :: acc)

let handshake ic oc ~host ~target ~headers =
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
            (refused ~status ~headers:(Cohttp.Header.to_list rheaders) body))

let default_max_message = 16 * 1024 * 1024

let of_channels ?(max_message = default_max_message) ?(headers = []) ~host
    ~target (ic, oc) =
  seed_rng ();
  ignore_sigpipe ();
  let t =
    {
      ic = Io.input ic;
      oc;
      write = Lwt_mutex.create ();
      max_message;
      closing = false;
      closed = false;
      shut = false;
      reading = false;
    }
  in
  Lwt.catch
    (fun () ->
      let* () = io (fun () -> handshake t.ic oc ~host ~target ~headers) in
      Lwt.return t)
    (fun e ->
      let* () = shutdown t in
      Lwt.fail e)

let send t e =
  if t.closing then Lwt.fail (transport "the session is closed")
  else
    write_frame t
      (Frame.create ~opcode:Text ~content:(Openai_realtime.encode e) ())

(* The server closed the session: answer with the same code, unless we
   closed it first, then close the connection. *)
let closed t (frame : Frame.t) =
  t.closed <- true;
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

let receive t =
  (* A message may come in several frames, between which come pings. *)
  let rec next message =
    let* frame =
      Lwt.catch
        (fun () ->
          t.reading <- true;
          let* f =
            io (fun () ->
                Ws.make_read_frame ~max_len:t.max_message ~mode t.ic t.oc ())
          in
          t.reading <- false;
          Lwt.return (Some f))
        (fun e ->
          t.reading <- false;
          (* The connection is over: release it. *)
          let* () = shutdown t in
          match e with
          (* It ends after we closed the session. *)
          | R.Error _ when t.closing -> Lwt.return None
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
            Lwt.fail (transport "a new message before the end of the last one")
        | Continuation, None -> Lwt.fail (transport "a continuation of nothing")
        | (Ctrl _ | Nonctrl _), _ -> Lwt.fail (transport "a reserved opcode"))
  and piece b (frame : Frame.t) =
    if Buffer.length b + String.length frame.content > t.max_message then
      Lwt.fail (transport "a message longer than max_message")
    else (
      Buffer.add_string b frame.content;
      if frame.final then
        Lwt.return (Some (Openai_realtime.decode (Buffer.contents b)))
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
      if t.closed then Lwt.return () else write_frame t (Frame.close 1000)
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
let connect_tcp host port =
  let* addrs =
    Lwt_unix.getaddrinfo host (string_of_int port)
      [ Unix.AI_SOCKTYPE Unix.SOCK_STREAM ]
  in
  let rec first last = function
    | [] -> (
        match last with
        | Some e -> Lwt.fail e
        | None -> Lwt.fail (transport ("no address for " ^ host)))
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

let connect ?authenticator ?max_message client ~model =
  seed_rng ();
  ignore_sigpipe ();
  let config = Openai_lwt.Client.config client in
  let base_url =
    match config.base_url with
    | Some b -> Some b
    | None -> Openai_api.Api.base_url
  in
  let url = Openai_realtime.url ?base_url ~model () in
  let uri = Uri.of_string url in
  let secure = Uri.scheme uri = Some "wss" in
  let host =
    match Uri.host uri with
    | Some h -> h
    | None -> invalid_arg "Openai_realtime_lwt.connect: no host"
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
    io (fun () ->
        let* tls =
          if not secure then Lwt.return None
          else
            match tls_config ?authenticator host with
            | Ok c -> Lwt.return (Some c)
            | Error m -> Lwt.fail (transport m)
        in
        let* fd = connect_tcp host port in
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
  of_channels ?max_message ~headers ~host:host_header ~target channels

module Private = struct
  module Io = Io
end
