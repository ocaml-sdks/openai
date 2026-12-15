(* A Realtime session with Lwt, against a scripted server at the other end
   of a socket pair: no network, no port. The same script as
   test_realtime_eio's, with the same output. The server reads the
   client's frames in websocket's server mode, which fails on a frame
   that the client did not mask. *)

module R = Openapi_runner
module E = Openai_api.Realtime
module Io = Openai_realtime_lwt.Private.Io
module Ws = Websocket.Make (Io)
module Frame = Websocket.Frame
module S = Openai_realtime_lwt

let ( let* ) = Lwt.bind

(* The server's side. *)
let server_write oc frame =
  let b = Buffer.create 64 in
  Ws.write_frame_to_buf ~mode:Server b frame;
  let* () = Lwt_io.write oc (Buffer.contents b) in
  Lwt_io.flush oc

let text ?(final = true) ?(opcode = Frame.Opcode.Text) content =
  Frame.create ~opcode ~final ~content ()

let server_read ic oc = Ws.make_read_frame ~mode:Server ic oc ()

(* Reads the request, prints it, and answers with [answer key]. *)
let accept ic oc answer =
  let* r = Ws.Request.read ic in
  match r with
  | `Ok req ->
      let h = Cohttp.Request.headers req in
      let get k = Option.value (Cohttp.Header.get h k) ~default:"-" in
      Printf.printf
        "  server: %s %s, host %s, upgrade %s, version %s, authorization %s\n"
        (Cohttp.Code.string_of_method (Cohttp.Request.meth req))
        (Cohttp.Request.resource req)
        (get "host") (get "upgrade")
        (get "sec-websocket-version")
        (get "authorization");
      let* () = Lwt_io.write oc (answer (get "sec-websocket-key")) in
      Lwt_io.flush oc
  | `Eof | `Invalid _ ->
      print_endline "  server: no request";
      Lwt.return ()

let switching key =
  Printf.sprintf
    "HTTP/1.1 101 Switching Protocols\r\n\
     Upgrade: websocket\r\n\
     Connection: Upgrade\r\n\
     Sec-WebSocket-Accept: %s\r\n\
     \r\n"
    (Websocket.b64_encoded_sha1sum (key ^ Websocket.websocket_uuid))

let with_pair server client =
  let a, b = Lwt_unix.socketpair Unix.PF_UNIX Unix.SOCK_STREAM 0 in
  let channels fd =
    ( Lwt_io.of_fd ~mode:Lwt_io.Input fd,
      Lwt_io.of_fd ~close:Lwt.return ~mode:Lwt_io.Output fd )
  in
  let* (), () =
    Lwt.both
      (let ic, oc = channels b in
       let* () = server (Io.input ic) oc in
       let* () = Lwt_io.flush oc in
       Lwt_io.close ic)
      (client (channels a))
  in
  (* The session has closed its connection. *)
  Printf.printf "  client: connection released: %b\n"
    (match Lwt_unix.state a with Closed -> true | Opened | Aborted _ -> false);
  Lwt.return ()

let show_error f =
  Lwt.catch f (function
    | R.Error e ->
        Format.printf "  client: error: %a@." R.pp_error e;
        Lwt.return ()
    | e -> Lwt.fail e)

let delta i d =
  Printf.sprintf
    {|{"type":"response.output_text.delta","event_id":"e%d","response_id":"r","item_id":"i","output_index":0,"content_index":0,"delta":%S}|}
    i d

let show_event : Openai_realtime.server_event -> string = function
  | Response_output_text_delta d when String.length d.delta > 100 ->
      Printf.sprintf "text delta of %d bytes" (String.length d.delta)
  | Response_output_text_delta d -> Printf.sprintf "text delta %S" d.delta
  | Error e -> Printf.sprintf "error event: %s" e.error.message
  | Other j ->
      Printf.sprintf "other: %s"
        (Result.get_ok (Jsont_bytesrw.encode_string Jsont.json j))
  | _ -> "another event"

let show_frame (f : Frame.t) =
  Printf.printf "  server: %s %s\n" (Frame.Opcode.to_string f.opcode) f.content

let create = E.Realtime_client_event_response_create.make

let session () =
  print_endline "== a session";
  with_pair
    (fun ic oc ->
      let* () = accept ic oc switching in
      let* f = server_read ic oc in
      show_frame f;
      let* () = server_write oc (text (delta 1 "Hel")) in
      let* () = server_write oc (Frame.create ~opcode:Ping ~content:"p1" ()) in
      let* f = server_read ic oc in
      show_frame f;
      (* A message in two frames, with a ping between them. *)
      let m = delta 2 "lo" in
      let half = String.length m / 2 in
      let* () = server_write oc (text ~final:false (String.sub m 0 half)) in
      let* () = server_write oc (Frame.create ~opcode:Ping ~content:"p2" ()) in
      let* () =
        server_write oc
          (text ~opcode:Continuation
             (String.sub m half (String.length m - half)))
      in
      let* _ = server_read ic oc in
      (* Larger than the reader's buffer, and than 64 KiB. *)
      let* () = server_write oc (text (delta 3 (String.make 100_000 'x'))) in
      let* () = server_write oc (text {|{"type":"future.event","x":1}|}) in
      let* () =
        server_write oc
          (text
             {|{"type":"error","event_id":"e3","error":{"type":"invalid_request_error","message":"Unknown parameter"}}|})
      in
      let* () = server_write oc (text "not an event") in
      let* () = server_write oc (Frame.close 1000) in
      let* f = server_read ic oc in
      Printf.printf "  server: %s, code %d\n"
        (Frame.Opcode.to_string f.opcode)
        (if String.length f.content >= 2 then
           (Char.code f.content.[0] lsl 8) lor Char.code f.content.[1]
         else -1);
      Lwt.return ())
    (fun channels ->
      let* s =
        S.of_channels
          ~headers:[ ("Authorization", "Bearer sk-test") ]
          ~host:"api.openai.com" ~target:"/v1/realtime?model=gpt-realtime"
          channels
      in
      let* () = S.send s (Response_create (create ())) in
      let rec loop () =
        Lwt.catch
          (fun () ->
            let* e = S.receive s in
            match e with
            | Some e ->
                Printf.printf "  client: %s\n" (show_event e);
                loop ()
            | None ->
                print_endline "  client: closed";
                Lwt.return ())
          (function
            | R.Error (Unexpected { body; _ }) ->
                (* Not the reason: it holds jsont's message. *)
                Printf.printf "  client: unexpected: %s\n" body;
                loop ()
            | e -> Lwt.fail e)
      in
      let* () = loop () in
      let* e = S.receive s in
      Printf.printf "  client: and again: %b\n" (e = None);
      show_error (fun () -> S.send s (Response_create (create ()))))

let refused name answer =
  Printf.printf "== %s\n" name;
  with_pair
    (fun ic oc -> accept ic oc answer)
    (fun channels ->
      show_error (fun () ->
          let* _ =
            S.of_channels ~host:"api.openai.com" ~target:"/v1/realtime?model=x"
              channels
          in
          Lwt.return ()))

(* The client closes the session, with no [receive] waiting: [close]
   reads the server's answer, and releases the connection. *)
let closing () =
  print_endline "== the client closes";
  with_pair
    (fun ic oc ->
      let* () = accept ic oc switching in
      let* () = server_write oc (text (delta 1 "unread")) in
      let* f = server_read ic oc in
      Printf.printf "  server: %s\n" (Frame.Opcode.to_string f.opcode);
      server_write oc (Frame.close 1000))
    (fun channels ->
      let* s =
        S.of_channels ~host:"api.openai.com" ~target:"/v1/realtime?model=x"
          channels
      in
      let* () = S.close s in
      let* e = S.receive s in
      Printf.printf "  client: then receive: %s\n"
        (match e with None -> "None" | Some e -> show_event e);
      Lwt.return ())

(* The server goes away after the handshake: each call fails with a
   [Transport] error, or gives [None] once the session is closed. *)
let broken () =
  print_endline "== a broken connection";
  with_pair
    (fun ic oc -> accept ic oc switching)
    (fun channels ->
      let* s =
        S.of_channels ~host:"api.openai.com" ~target:"/v1/realtime?model=x"
          channels
      in
      let outcome name f =
        let* r =
          Lwt.catch
            (fun () ->
              let* v = f () in
              Lwt.return (match v with `Ok -> "ok" | `None -> "None"))
            (function
              | R.Error (Transport _) -> Lwt.return "transport error"
              | R.Error e -> Lwt.return (Format.asprintf "%a" R.pp_error e)
              | e -> Lwt.fail e)
        in
        Printf.printf "  client: %s: %s\n" name r;
        Lwt.return ()
      in
      let send () =
        let* () = S.send s (Response_create (create ())) in
        Lwt.return `Ok
      in
      let receive () =
        let* e = S.receive s in
        Lwt.return (match e with Some _ -> `Ok | None -> `None)
      in
      let* () = outcome "receive" receive in
      let* () = outcome "send" send in
      let* () = outcome "send" send in
      let* () =
        outcome "close" (fun () ->
            let* () = S.close s in
            Lwt.return `Ok)
      in
      outcome "receive" receive)

let () =
  Mirage_crypto_rng_unix.use_default ();
  Lwt_main.run
    (let* () = session () in
     let body =
       {|{"error":{"message":"Incorrect API key provided","type":"invalid_request_error","code":"invalid_api_key"}}|}
     in
     let* () =
       refused "a wrong key" (fun _ ->
           Printf.sprintf
             "HTTP/1.1 401 Unauthorized\r\n\
              Content-Type: application/json\r\n\
              Content-Length: %d\r\n\
              \r\n\
              %s"
             (String.length body) body)
     in
     let* () =
       refused "a wrong Sec-WebSocket-Accept" (fun _ -> switching "another key")
     in
     let* () = closing () in
     broken ())
