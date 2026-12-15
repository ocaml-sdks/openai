(* A Realtime session with Lwt, against a scripted server at the other end
   of a socket pair: no network, no port. The same script as
   test_websocket_eio's, with the same output. The server reads the
   client's frames in websocket's server mode, which fails on a frame
   that the client did not mask. *)

module R = Openapi_runner
module E = Openai_api.Realtime
module Io = Openai_websocket_lwt.Private.Io
module Ws = Websocket.Make (Io)
module Frame = Websocket.Frame
module S = Openai_websocket_lwt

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

(* The server's last line comes after the client's: the two run at
   once. *)
let session () =
  print_endline "== a session";
  let last = ref "" in
  Lwt.map (fun () -> print_string !last)
  @@ with_pair
       (fun ic oc ->
         let* () = accept ic oc switching in
         let* f = server_read ic oc in
         show_frame f;
         let* () = server_write oc (text (delta 1 "Hel")) in
         let* () =
           server_write oc (Frame.create ~opcode:Ping ~content:"p1" ())
         in
         let* f = server_read ic oc in
         show_frame f;
         (* A message in two frames, with a ping between them. *)
         let m = delta 2 "lo" in
         let half = String.length m / 2 in
         let* () = server_write oc (text ~final:false (String.sub m 0 half)) in
         let* () =
           server_write oc (Frame.create ~opcode:Ping ~content:"p2" ())
         in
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
         last :=
           Printf.sprintf "  server: %s, code %d\n"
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

(* Live: as the Eio test. *)
module L = Openai_api.Live

let live_session =
  {|{"id":"live_abc123","model":"gpt-live-1.1","status":"active","expires_at":1788555600,"input":[],"audio":{"format":{"type":"audio/pcm","rate":24000},"output":{"voice":"marin"}},"delegation":{"type":"client"}}|}

let live_client s =
  (Result.get_ok (Jsont_bytesrw.decode_string L.Live_client_event.jsont s))
    .type_

let session_start =
  live_client
    {|{"type":"session.start","event_id":"evt_start_001","session":{"model":"gpt-live-1.1","audio":{"format":{"type":"audio/pcm","rate":24000},"output":{"voice":"marin"}},"delegation":{"type":"client"}}}|}

let session_close =
  live_client {|{"type":"session.close","event_id":"evt_close_001"}|}

let show_live : Openai_live.Primary.server_event -> string = function
  | Session_started e -> Printf.sprintf "session.started: %s" e.session.id
  | Session_output_transcript_delta d ->
      Printf.sprintf "transcript delta %S" d.delta
  | Session_closed e ->
      Printf.sprintf "session.closed: %s, %d seconds" e.reason e.usage.seconds
  | _ -> "another event"

(* A Live session that the client closes with session.close: the server
   answers session.closed, then ends the connection without a WebSocket
   close, which ends the session as a close would. *)
let live () =
  print_endline "== a Live session";
  with_pair
    (fun ic oc ->
      let* () = accept ic oc switching in
      let* f = server_read ic oc in
      Printf.printf "  server: text %s\n" f.content;
      let* () =
        server_write oc
          (text
             (Printf.sprintf
                {|{"type":"session.started","event_id":"e1","client_event_id":"evt_start_001","session":%s}|}
                live_session))
      in
      let* () =
        server_write oc
          (text
             {|{"type":"session.output_transcript.delta","event_id":"e2","delta":"Hello","start_ms":0,"end_ms":400}|})
      in
      let* f = server_read ic oc in
      Printf.printf "  server: text %s\n" f.content;
      server_write oc
        (text
           (Printf.sprintf
              {|{"type":"session.closed","event_id":"e3","client_event_id":"evt_close_001","reason":"close_requested","session":%s,"usage":{"seconds":45}}|}
              live_session)))
    (fun channels ->
      let* s =
        S.Live.of_channels ~host:"api.openai.com" ~target:"/v1/live/sessions"
          ~headers:[ ("Authorization", "Bearer sk-test") ]
          channels
      in
      let* () = S.send s session_start in
      let rec loop () =
        let* e = S.receive s in
        match e with
        | Some e ->
            Printf.printf "  client: %s\n" (show_live e);
            let* () =
              match e with
              | Session_output_transcript_delta _ -> S.send s session_close
              | _ -> Lwt.return ()
            in
            loop ()
        | None ->
            Printf.printf "  client: closed, close code %s\n"
              (match S.close_code s with
              | Some c -> string_of_int c
              | None -> "none");
            Lwt.return ()
      in
      let* () = show_error loop in
      show_error (fun () ->
          let* () = S.close s in
          print_endline "  client: close: ok";
          Lwt.return ()))

(* A wrong key, as OpenAI refuses it on Live: a JSON body, labelled as
   text. *)
let live_refused () =
  print_endline "== a Live session with a wrong key";
  let body =
    {|{"error":{"message":"Incorrect API key provided","type":"invalid_request_error","code":"invalid_api_key"}}|}
  in
  with_pair
    (fun ic oc ->
      accept ic oc (fun _ ->
          Printf.sprintf
            "HTTP/1.1 401 Unauthorized\r\n\
             Content-Type: text/plain\r\n\
             Content-Length: %d\r\n\
             \r\n\
             %s"
            (String.length body) body))
    (fun channels ->
      show_error (fun () ->
          let* _ =
            S.Live.of_channels ~host:"api.openai.com"
              ~target:"/v1/live/sessions" channels
          in
          Lwt.return ()))

(* The Responses API over WebSocket: the spec's examples, on a lane. *)
module Rw = Openai_responses_ws

let response_json =
  {|{"id":"resp_1","object":"response","created_at":1740855869,"status":"completed","completed_at":1740855870,"error":null,"incomplete_details":null,"input":[],"instructions":null,"max_output_tokens":null,"model":"gpt-6.2-astra","output":[{"id":"msg_1","type":"message","role":"assistant","content":[{"type":"output_text","text":"Hello","annotations":[],"logprobs":[]}],"status":"completed"}],"previous_response_id":null,"store":false,"temperature":1,"text":{"format":{"type":"text"}},"tool_choice":"auto","tools":[],"top_p":1,"truncation":"disabled","usage":{"input_tokens":5,"output_tokens":1,"output_tokens_details":{"reasoning_tokens":0},"total_tokens":6,"input_tokens_details":{"cached_tokens":0}},"user":null,"metadata":{},"parallel_tool_calls":true}|}

let responses_script =
  [
    Printf.sprintf
      {|{"type":"response.created","response":%s,"sequence_number":0,"stream_id":"lane_1"}|}
      response_json;
    {|{"type":"response.output_text.delta","item_id":"msg_1","output_index":0,"content_index":0,"delta":"Hello","sequence_number":1,"logprobs":[],"stream_id":"lane_1"}|};
    Printf.sprintf
      {|{"type":"response.completed","response":%s,"sequence_number":2,"stream_id":"lane_1"}|}
      response_json;
    {|{"type":"error","status":400,"error":{"type":"invalid_request_error","code":"previous_response_not_found","message":"Previous response with id 'resp_0' not found.","param":"previous_response_id"}}|};
  ]

let response_create =
  match
    Jsont_bytesrw.decode_string
      Openai_api.Responses.Responses_client_event.jsont
      {|{"type":"response.create","stream_id":"lane_1","model":"gpt-6.2-astra","input":"Say hello."}|}
  with
  | Ok e -> e.type_
  | Error e -> failwith e

let show_responses (e : Rw.server_event) =
  Printf.sprintf "%s%s"
    (match e.stream_id with Some l -> l ^ ": " | None -> "")
    (match e.event with
    | Stream (Response_created _) -> "response.created"
    | Stream (Response_output_text_delta d) ->
        Printf.sprintf "text delta %S" d.delta
    | Stream (Response_completed c) ->
        Printf.sprintf "response.completed: %s, %d output tokens" c.response.id
          (match c.response.usage with Some u -> u.output_tokens | None -> 0)
    | Error e ->
        Printf.sprintf "error %d: %s"
          (Option.value e.status ~default:0)
          e.error.message
    | _ -> "another event")

(* Two turns' events on one connection, then the client closes it. *)
let responses () =
  print_endline "== responses over WebSocket";
  with_pair
    (fun ic oc ->
      let* () = accept ic oc switching in
      let* f = server_read ic oc in
      Printf.printf "  server: text %s\n" f.content;
      let* () =
        Lwt_list.iter_s (fun e -> server_write oc (text e)) responses_script
      in
      let* f = server_read ic oc in
      Printf.printf "  server: %s\n" (Frame.Opcode.to_string f.opcode);
      server_write oc (Frame.close 1000))
    (fun channels ->
      let* s =
        S.Responses.of_channels ~host:"api.openai.com" ~target:"/v1/responses"
          channels
      in
      let* () = S.send s response_create in
      let rec loop () =
        let* e = S.receive s in
        match e with
        | Some e ->
            Printf.printf "  client: %s\n" (show_responses e);
            let* () =
              match e.event with Error _ -> S.close s | _ -> Lwt.return ()
            in
            loop ()
        | None ->
            Printf.printf "  client: closed, close code %s\n"
              (match S.close_code s with
              | Some c -> string_of_int c
              | None -> "none");
            Lwt.return ()
      in
      show_error loop)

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
     let* () = broken () in
     let* () = live () in
     let* () = live_refused () in
     responses ())
