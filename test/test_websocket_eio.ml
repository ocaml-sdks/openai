(* A Realtime session with Eio, against a scripted server at the other end
   of a socket pair: no network, no port. The server reads the client's
   frames in websocket's server mode, which fails on a frame that the
   client did not mask. *)

module R = Openapi_runner
module E = Openai_api.Realtime
module Ws = Websocket.Make (Cohttp_eio.Private.IO)
module Frame = Websocket.Frame
module S = Openai_websocket_eio

let () =
  Mirage_crypto_rng_unix.use_default ();
  print_endline "== URLs";
  List.iter
    (fun base_url ->
      Printf.printf "  %s: %s\n"
        (Option.value base_url ~default:"(default)")
        (try Openai_realtime.url ?base_url ~model:"gpt-realtime" ()
         with Invalid_argument m -> m))
    [
      None;
      Some "http://localhost:8080/v1/";
      Some "HTTPS://example.com/openai";
      Some "ftp://example.com";
    ];
  Printf.printf "  a model to encode: %s\n"
    (Openai_realtime.url ~model:"a b&c=d" ());
  print_endline "== an event to send";
  Printf.printf "  %s\n"
    (Openai_realtime.encode
       (Response_create (E.Realtime_client_event_response_create.make ())))

(* The server's side. *)
let server_write oc frame =
  let b = Buffer.create 64 in
  Ws.write_frame_to_buf ~mode:Server b frame;
  Eio.Buf_write.string oc (Buffer.contents b);
  Eio.Buf_write.flush oc

let text ?(final = true) ?(opcode = Frame.Opcode.Text) content =
  Frame.create ~opcode ~final ~content ()

let server_read ic oc = Ws.make_read_frame ~mode:Server ic oc ()

(* Reads the request, prints it, and answers with [answer key]. *)
let accept ic oc answer =
  match Ws.Request.read ic with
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
      Eio.Buf_write.string oc (answer (get "sec-websocket-key"));
      Eio.Buf_write.flush oc
  | `Eof | `Invalid _ -> print_endline "  server: no request"

let switching key =
  Printf.sprintf
    "HTTP/1.1 101 Switching Protocols\r\n\
     Upgrade: websocket\r\n\
     Connection: Upgrade\r\n\
     Sec-WebSocket-Accept: %s\r\n\
     \r\n"
    (Websocket.b64_encoded_sha1sum (key ^ Websocket.websocket_uuid))

let with_pair ~sw server client =
  let a, b = Eio_unix.Net.socketpair_stream ~sw () in
  Eio.Fiber.both
    (fun () ->
      let ic = Eio.Buf_read.of_flow ~max_size:1_000_000 b in
      Eio.Buf_write.with_flow b (fun oc -> server ic oc);
      Eio.Flow.shutdown b `All)
    (fun () -> client a)

let show_error f =
  try f ()
  with R.Error e -> Format.printf "  client: error: %a@." R.pp_error e

let delta i d =
  Printf.sprintf
    {|{"type":"response.output_text.delta","event_id":"e%d","response_id":"r","item_id":"i","output_index":0,"content_index":0,"delta":%S}|}
    i d

let show_event : Openai_realtime.server_event -> string = function
  | Response_output_text_delta d -> Printf.sprintf "text delta %S" d.delta
  | Error e -> Printf.sprintf "error event: %s" e.error.message
  | Other j ->
      Printf.sprintf "other: %s"
        (Result.get_ok (Jsont_bytesrw.encode_string Jsont.json j))
  | _ -> "another event"

(* The server's last line comes after the client's: the two run at
   once. *)
let session ~sw =
  print_endline "== a session";
  let last = ref "" in
  Fun.protect ~finally:(fun () -> print_string !last) @@ fun () ->
  with_pair ~sw
    (fun ic oc ->
      accept ic oc switching;
      (match server_read ic oc with
      | f ->
          Printf.printf "  server: %s %s\n"
            (Frame.Opcode.to_string f.opcode)
            f.content);
      server_write oc (text (delta 1 "Hel"));
      server_write oc (Frame.create ~opcode:Ping ~content:"p1" ());
      (match server_read ic oc with
      | f ->
          Printf.printf "  server: %s %s\n"
            (Frame.Opcode.to_string f.opcode)
            f.content);
      (* A message in two frames, with a ping between them. *)
      let m = delta 2 "lo" in
      let half = String.length m / 2 in
      server_write oc (text ~final:false (String.sub m 0 half));
      server_write oc (Frame.create ~opcode:Ping ~content:"p2" ());
      server_write oc
        (text ~opcode:Continuation (String.sub m half (String.length m - half)));
      ignore (server_read ic oc);
      server_write oc (text {|{"type":"future.event","x":1}|});
      server_write oc
        (text
           {|{"type":"error","event_id":"e3","error":{"type":"invalid_request_error","message":"Unknown parameter"}}|});
      server_write oc (text "not an event");
      server_write oc (Frame.close 1000);
      match server_read ic oc with
      | f ->
          last :=
            Printf.sprintf "  server: %s, code %d\n"
              (Frame.Opcode.to_string f.opcode)
              (if String.length f.content >= 2 then
                 (Char.code f.content.[0] lsl 8) lor Char.code f.content.[1]
               else -1))
    (fun flow ->
      let s =
        S.of_flow ~sw
          ~headers:[ ("Authorization", "Bearer sk-test") ]
          ~host:"api.openai.com" ~target:"/v1/realtime?model=gpt-realtime" flow
      in
      S.send s
        (Response_create (E.Realtime_client_event_response_create.make ()));
      let rec loop () =
        match S.receive s with
        | Some e ->
            Printf.printf "  client: %s\n" (show_event e);
            loop ()
        | None -> print_endline "  client: closed"
        | exception R.Error (Unexpected { body; _ }) ->
            (* Not the reason: it holds jsont's message. *)
            Printf.printf "  client: unexpected: %s\n" body;
            loop ()
      in
      loop ();
      Printf.printf "  client: and again: %b\n" (S.receive s = None);
      show_error (fun () ->
          S.send s
            (Response_create (E.Realtime_client_event_response_create.make ()))))

let refused ~sw name answer =
  Printf.printf "== %s\n" name;
  with_pair ~sw
    (fun ic oc -> accept ic oc answer)
    (fun flow ->
      show_error (fun () ->
          ignore
            (S.of_flow ~sw ~host:"api.openai.com" ~target:"/v1/realtime?model=x"
               flow)))

(* The server goes away after the handshake: each call fails with a
   [Transport] error, or gives [None] once the session is closed. *)
let broken ~sw =
  print_endline "== a broken connection";
  with_pair ~sw
    (fun ic oc -> accept ic oc switching)
    (fun flow ->
      let s =
        S.of_flow ~sw ~host:"api.openai.com" ~target:"/v1/realtime?model=x" flow
      in
      let outcome name f =
        Printf.printf "  client: %s: %s\n" name
          (match f () with
          | `Ok -> "ok"
          | `None -> "None"
          | exception R.Error (Transport _) -> "transport error"
          | exception R.Error e -> Format.asprintf "%a" R.pp_error e)
      in
      let send () =
        S.send s
          (Response_create (E.Realtime_client_event_response_create.make ()));
        `Ok
      in
      let receive () = match S.receive s with Some _ -> `Ok | None -> `None in
      outcome "receive" receive;
      outcome "send" send;
      outcome "send" send;
      outcome "close" (fun () ->
          S.close s;
          `Ok);
      outcome "receive" receive)

(* Live: the spec's examples of the events. *)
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
let live ~sw =
  print_endline "== a Live session";
  with_pair ~sw
    (fun ic oc ->
      accept ic oc switching;
      let f = server_read ic oc in
      Printf.printf "  server: text %s\n" f.content;
      server_write oc
        (text
           (Printf.sprintf
              {|{"type":"session.started","event_id":"e1","client_event_id":"evt_start_001","session":%s}|}
              live_session));
      server_write oc
        (text
           {|{"type":"session.output_transcript.delta","event_id":"e2","delta":"Hello","start_ms":0,"end_ms":400}|});
      let f = server_read ic oc in
      Printf.printf "  server: text %s\n" f.content;
      server_write oc
        (text
           (Printf.sprintf
              {|{"type":"session.closed","event_id":"e3","client_event_id":"evt_close_001","reason":"close_requested","session":%s,"usage":{"seconds":45}}|}
              live_session)))
    (fun flow ->
      let s =
        S.Live.of_flow ~sw ~host:"api.openai.com" ~target:"/v1/live/sessions"
          ~headers:[ ("Authorization", "Bearer sk-test") ]
          flow
      in
      S.send s session_start;
      let rec loop () =
        match S.receive s with
        | Some e ->
            Printf.printf "  client: %s\n" (show_live e);
            (match e with
            | Session_output_transcript_delta _ -> S.send s session_close
            | _ -> ());
            loop ()
        | None ->
            Printf.printf "  client: closed, close code %s\n"
              (match S.close_code s with
              | Some c -> string_of_int c
              | None -> "none")
      in
      show_error loop;
      show_error (fun () ->
          S.close s;
          print_endline "  client: close: ok"))

(* A wrong key, as OpenAI refuses it on Live: a JSON body, labelled as
   text. *)
let live_refused ~sw =
  print_endline "== a Live session with a wrong key";
  let body =
    {|{"error":{"message":"Incorrect API key provided","type":"invalid_request_error","code":"invalid_api_key"}}|}
  in
  with_pair ~sw
    (fun ic oc ->
      accept ic oc (fun _ ->
          Printf.sprintf
            "HTTP/1.1 401 Unauthorized\r\n\
             Content-Type: text/plain\r\n\
             Content-Length: %d\r\n\
             \r\n\
             %s"
            (String.length body) body))
    (fun flow ->
      show_error (fun () ->
          ignore
            (S.Live.of_flow ~sw ~host:"api.openai.com"
               ~target:"/v1/live/sessions" flow)))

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
let responses ~sw =
  print_endline "== responses over WebSocket";
  with_pair ~sw
    (fun ic oc ->
      accept ic oc switching;
      let f = server_read ic oc in
      Printf.printf "  server: text %s\n" f.content;
      List.iter (fun e -> server_write oc (text e)) responses_script;
      let f = server_read ic oc in
      Printf.printf "  server: %s\n" (Frame.Opcode.to_string f.opcode);
      server_write oc (Frame.close 1000))
    (fun flow ->
      let s =
        S.Responses.of_flow ~sw ~host:"api.openai.com" ~target:"/v1/responses"
          flow
      in
      S.send s response_create;
      let rec loop () =
        match S.receive s with
        | Some e ->
            Printf.printf "  client: %s\n" (show_responses e);
            (match e.event with Error _ -> S.close s | _ -> ());
            loop ()
        | None ->
            Printf.printf "  client: closed, close code %s\n"
              (match S.close_code s with
              | Some c -> string_of_int c
              | None -> "none")
      in
      show_error loop)

let () =
  Eio_main.run @@ fun _ ->
  Eio.Switch.run @@ fun sw ->
  session ~sw;
  let body =
    {|{"error":{"message":"Incorrect API key provided","type":"invalid_request_error","code":"invalid_api_key"}}|}
  in
  refused ~sw "a wrong key" (fun _ ->
      Printf.sprintf
        "HTTP/1.1 401 Unauthorized\r\n\
         Content-Type: application/json\r\n\
         Content-Length: %d\r\n\
         \r\n\
         %s"
        (String.length body) body);
  refused ~sw "a wrong Sec-WebSocket-Accept" (fun _ -> switching "another key");
  broken ~sw;
  live ~sw;
  live_refused ~sw;
  responses ~sw
