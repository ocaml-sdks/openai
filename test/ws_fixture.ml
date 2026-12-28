(* What test_websocket_lwt and test_websocket_eio share: a scripted
   WebSocket server, its scripts, and the events that the clients send and
   print. The server is a thread that accepts one connection on a local
   port and runs a script, with blocking Unix calls, so that it serves the
   Lwt and the Eio clients alike. Frames are
   navette-ws's, read in server mode, which fails on a frame that the
   client did not mask. The script's lines go to a log, which the test
   prints after the client's, so that the output does not depend on how
   the two interleave. *)

module Frame = Navette_ws.Frame

type conn = {
  fd : Unix.file_descr;
  mutable pending : string;  (** Read, not parsed yet. *)
  parser : Frame.Parser.t;
}

let log_lines = ref []
let log_mutex = Mutex.create ()

let log fmt =
  Printf.ksprintf
    (fun s ->
      Mutex.lock log_mutex;
      log_lines := ("  server: " ^ s) :: !log_lines;
      Mutex.unlock log_mutex)
    fmt

(* Reads more, or raises [End_of_file], within 10 seconds. *)
let more c =
  match Unix.select [ c.fd ] [] [] 10. with
  | [], _, _ -> failwith "the client sent nothing for 10 seconds"
  | _ ->
      let b = Bytes.create 65536 in
      let n = Unix.read c.fd b 0 (Bytes.length b) in
      if n = 0 then raise End_of_file;
      c.pending <- c.pending ^ Bytes.sub_string b 0 n

let rec write_all fd s off =
  if off < String.length s then
    let n = Unix.write_substring fd s off (String.length s - off) in
    write_all fd s (off + n)

let write c s = write_all c.fd s 0

let header lines name =
  List.find_map
    (fun l ->
      match String.index_opt l ':' with
      | Some i when String.lowercase_ascii (String.sub l 0 i) = name ->
          Some (String.trim (String.sub l (i + 1) (String.length l - i - 1)))
      | _ -> None)
    lines

(* Reads the request, logs it, and answers with [answer key]. *)
let accept c answer =
  let rec find s i =
    if i + 4 > String.length s then None
    else if String.sub s i 4 = "\r\n\r\n" then Some i
    else find s (i + 1)
  in
  let rec head () =
    match find c.pending 0 with
    | Some i ->
        let h = String.sub c.pending 0 i in
        c.pending <-
          String.sub c.pending (i + 4) (String.length c.pending - i - 4);
        h
    | None ->
        more c;
        head ()
  in
  let lines = String.split_on_char '\n' (head ()) |> List.map String.trim in
  let get k = Option.value (header lines k) ~default:"-" in
  let host = get "host" in
  log "%s, host %s, upgrade %s, version %s, authorization %s" (List.hd lines)
    (if String.starts_with ~prefix:"127.0.0.1:" host then "local" else host)
    (get "upgrade")
    (get "sec-websocket-version")
    (get "authorization");
  write c (answer (get "sec-websocket-key"))

let switching key =
  Printf.sprintf
    "HTTP/1.1 101 Switching Protocols\r\n\
     Upgrade: websocket\r\n\
     Connection: Upgrade\r\n\
     Sec-WebSocket-Accept: %s\r\n\
     \r\n"
    (Navette_ws.Handshake.accept_key key)

let refusal ~status ~content_type body _key =
  Printf.sprintf
    "HTTP/1.1 %s\r\nContent-Type: %s\r\nContent-Length: %d\r\n\r\n%s" status
    content_type (String.length body) body

let rec read_frame c =
  let used, r =
    Frame.Parser.step_string c.parser c.pending ~off:0
      ~len:(String.length c.pending)
  in
  c.pending <- String.sub c.pending used (String.length c.pending - used);
  match r with
  | `Frame f -> f
  | `Error _ -> failwith "an invalid frame"
  | `Need_input ->
      more c;
      read_frame c

let write_frame c f = write c (Frame.encode ~mask:None f)

let text ?(fin = true) ?(opcode = Frame.Text) payload =
  { Frame.fin; opcode; payload }

let ping payload = { Frame.fin = true; opcode = Ping; payload }
let send_close c code = write c (Frame.encode_close ~code ~mask:None ())

(* A frame as the log shows it, with the code of a close. *)
let show (f : Frame.t) =
  match f.opcode with
  | Close -> (
      match Frame.decode_close_payload f.payload with
      | Ok (Some (code, _)) -> Printf.sprintf "close, code %d" code
      | _ -> "close")
  | o -> Printf.sprintf "%s %s" (Frame.opcode_to_string o) f.payload

(* Ends the connection without a close frame, as a server that goes
   away: the client reads its end. *)
let hang_up c = Unix.shutdown c.fd Unix.SHUTDOWN_SEND

(* After the script: the client must close the connection. *)
let released c =
  let rec eof () =
    match more c with () -> eof () | exception End_of_file -> true
  in
  let r =
    try eof () with Failure _ | Unix.Unix_error _ | Sys_error _ -> false
  in
  log "connection released: %b" r;
  Unix.close c.fd

(* [start script] is a port, and a function that waits for the script's
   end and gives its log. *)
let start script =
  let sock = Unix.socket Unix.PF_INET Unix.SOCK_STREAM 0 in
  Unix.setsockopt sock Unix.SO_REUSEADDR true;
  Unix.bind sock (Unix.ADDR_INET (Unix.inet_addr_loopback, 0));
  Unix.listen sock 1;
  let port =
    match Unix.getsockname sock with Unix.ADDR_INET (_, p) -> p | _ -> 0
  in
  let thread =
    Thread.create
      (fun () ->
        let fd, _ = Unix.accept sock in
        Unix.close sock;
        let c =
          { fd; pending = ""; parser = Frame.Parser.create ~mode:`Server }
        in
        (try script c with
        | End_of_file -> log "the client closed the connection"
        | Failure m -> log "failed: %s" m);
        released c)
      ()
  in
  let finish () =
    Thread.join thread;
    Mutex.lock log_mutex;
    let l = List.rev !log_lines in
    log_lines := [];
    Mutex.unlock log_mutex;
    l
  in
  (port, finish)

(* The base URL of a client of the server at [port]. *)
let base_url port = Printf.sprintf "http://127.0.0.1:%d/v1" port

(* The scripts. *)

let delta i d =
  Printf.sprintf
    {|{"type":"response.output_text.delta","event_id":"e%d","response_id":"r","item_id":"i","output_index":0,"content_index":0,"delta":%S}|}
    i d

(* Answers a ping, puts together a message in two frames with a ping
   between them, sends a message larger than 64 KiB, events that the
   client does not know or cannot decode, then closes the session. *)
let session c =
  accept c switching;
  log "%s" (show (read_frame c));
  write_frame c (text (delta 1 "Hel"));
  write_frame c (ping "p1");
  log "%s" (show (read_frame c));
  let m = delta 2 "lo" in
  let half = String.length m / 2 in
  write_frame c (text ~fin:false (String.sub m 0 half));
  write_frame c (ping "p2");
  write_frame c
    (text ~opcode:Continuation (String.sub m half (String.length m - half)));
  ignore (read_frame c);
  write_frame c (text (delta 3 (String.make 100_000 'x')));
  write_frame c (text {|{"type":"future.event","x":1}|});
  write_frame c
    (text
       {|{"type":"error","event_id":"e3","error":{"type":"invalid_request_error","message":"Unknown parameter"}}|});
  write_frame c (text "not an event");
  send_close c 1000;
  log "%s" (show (read_frame c))

let refused answer c = accept c answer

let wrong_key =
  refused
    (refusal ~status:"401 Unauthorized" ~content_type:"application/json"
       {|{"error":{"message":"Incorrect API key provided","type":"invalid_request_error","code":"invalid_api_key"}}|})

let wrong_accept = refused (fun _ -> switching "another key")

(* The client closes the session, with an event that it did not read. *)
let closing c =
  accept c switching;
  write_frame c (text (delta 1 "unread"));
  log "%s" (show (read_frame c));
  send_close c 1000

(* The server goes away after the handshake. *)
let broken c =
  accept c switching;
  hang_up c

let live_session =
  {|{"id":"live_abc123","model":"gpt-live-1.1","status":"active","expires_at":1788555600,"input":[],"audio":{"format":{"type":"audio/pcm","rate":24000},"output":{"voice":"marin"}},"delegation":{"type":"client"}}|}

(* A Live session that the client closes with session.close: the server
   answers session.closed, then ends the connection without a WebSocket
   close, which ends the session as a close would. *)
let live c =
  accept c switching;
  log "%s" (show (read_frame c));
  write_frame c
    (text
       (Printf.sprintf
          {|{"type":"session.started","event_id":"e1","client_event_id":"evt_start_001","session":%s}|}
          live_session));
  write_frame c
    (text
       {|{"type":"session.output_transcript.delta","event_id":"e2","delta":"Hello","start_ms":0,"end_ms":400}|});
  log "%s" (show (read_frame c));
  write_frame c
    (text
       (Printf.sprintf
          {|{"type":"session.closed","event_id":"e3","client_event_id":"evt_close_001","reason":"close_requested","session":%s,"usage":{"seconds":45}}|}
          live_session));
  hang_up c

(* A wrong key, as OpenAI refuses it on Live: a JSON body, labelled as
   text. *)
let live_refused =
  refused
    (refusal ~status:"401 Unauthorized" ~content_type:"text/plain"
       {|{"error":{"message":"Incorrect API key provided","type":"invalid_request_error","code":"invalid_api_key"}}|})

let response_json =
  {|{"id":"resp_1","object":"response","created_at":1740855869,"status":"completed","completed_at":1740855870,"error":null,"incomplete_details":null,"input":[],"instructions":null,"max_output_tokens":null,"model":"gpt-6.2-astra","output":[{"id":"msg_1","type":"message","role":"assistant","content":[{"type":"output_text","text":"Hello","annotations":[],"logprobs":[]}],"status":"completed"}],"previous_response_id":null,"store":false,"temperature":1,"text":{"format":{"type":"text"}},"tool_choice":"auto","tools":[],"top_p":1,"truncation":"disabled","usage":{"input_tokens":5,"output_tokens":1,"output_tokens_details":{"reasoning_tokens":0},"total_tokens":6,"input_tokens_details":{"cached_tokens":0}},"user":null,"metadata":{},"parallel_tool_calls":true}|}

(* The Responses API over WebSocket: the spec's examples, two turns'
   events on one connection, then the client closes it. *)
let responses c =
  accept c switching;
  log "%s" (show (read_frame c));
  List.iter
    (fun e -> write_frame c (text e))
    [
      Printf.sprintf
        {|{"type":"response.created","response":%s,"sequence_number":0,"stream_id":"lane_1"}|}
        response_json;
      {|{"type":"response.output_text.delta","item_id":"msg_1","output_index":0,"content_index":0,"delta":"Hello","sequence_number":1,"logprobs":[],"stream_id":"lane_1"}|};
      Printf.sprintf
        {|{"type":"response.completed","response":%s,"sequence_number":2,"stream_id":"lane_1"}|}
        response_json;
      {|{"type":"error","status":400,"error":{"type":"invalid_request_error","code":"previous_response_not_found","message":"Previous response with id 'resp_0' not found.","param":"previous_response_id"}}|};
    ];
  log "%s" (show (read_frame c));
  send_close c 1000

(* The clients' events, and how they print the server's. *)

module L = Openai_api.Live
module Rw = Openai_responses_ws

let response_create_event =
  Openai_api.Realtime.Realtime_client_event_response_create.make

let show_event : Openai_realtime.server_event -> string = function
  | Response_output_text_delta d when String.length d.delta > 100 ->
      Printf.sprintf "text delta of %d bytes" (String.length d.delta)
  | Response_output_text_delta d -> Printf.sprintf "text delta %S" d.delta
  | Error e -> Printf.sprintf "error event: %s" e.error.message
  | Other j ->
      Printf.sprintf "other: %s"
        (Result.get_ok (Jsont_bytesrw.encode_string Jsont.json j))
  | _ -> "another event"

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

let show_close_code = function Some c -> string_of_int c | None -> "none"
