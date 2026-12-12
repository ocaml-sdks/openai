(* checks/stream with Openai_lwt and libcurl. *)

open Common

let run name f items print =
  Lwt.catch
    (fun () -> Lwt.map (fun r -> line name !items (print r)) (f ()))
    (function
      | Openai_lwt.Error e -> Lwt.return (line name !items (error e))
      | e -> Lwt.fail e)

(* A section: each case's events, and the result or the error. *)
let section ?(cases = cases) title stream op on_event result =
  print_endline title;
  Lwt_main.run
    (Lwt_list.iter_s
       (fun name ->
         let items = ref [] in
         let on_event e =
           items := on_event e :: !items;
           Lwt.return_unit
         in
         run name (fun () -> stream ~on_event (op name)) items result)
       cases)

let upload client (name, filename, short) =
  let read = reader ~short in
  Lwt.bind
    (Lwt.catch
       (fun () ->
         Lwt.map uploaded
           (Openai_lwt.upload_in_parts ~part_size:8 client
              (upload_request filename) (fun n -> Lwt.return (read n))))
       (function
         | Openai_lwt.Error e -> Lwt.return (error e)
         | Invalid_argument m -> Lwt.return (invalid m)
         | e -> Lwt.fail e))
    (fun result ->
      Lwt.map
        (fun status -> upload_line name result status)
        (Openai_lwt.run client last_upload_op))

let () =
  let client = Openai_lwt.Client.from_env () in
  print_endline "chat_stream";
  Lwt_main.run
    (Lwt_list.iter_s
       (fun name ->
         let items = ref [] in
         let on_chunk c =
           items := piece c :: !items;
           Lwt.return_unit
         in
         run name
           (fun () ->
             Openai_lwt.chat_stream ~on_chunk
               (Openai_lwt.Client.with_ ~retry:Openai_lwt.no_retry client)
               (chat_op name))
           items completion)
       cases);
  print_endline "responses_stream";
  Lwt_main.run
    (Lwt_list.iter_s
       (fun name ->
         let items = ref [] in
         let on_event e =
           items := event e :: !items;
           Lwt.return_unit
         in
         run name
           (fun () ->
             Openai_lwt.responses_stream ~on_event
               (Openai_lwt.Client.with_ ~retry:Openai_lwt.no_retry client)
               (responses_op name))
           items response)
       cases);
  let no_retry = Openai_lwt.no_retry in
  section "speech_stream"
    (fun ~on_event op ->
      Openai_lwt.speech_stream ~on_event
        (Openai_lwt.Client.with_ ~retry:no_retry client)
        op)
    speech_op speech_event audio;
  section "transcription_stream"
    (fun ~on_event op ->
      Openai_lwt.transcription_stream ~on_event
        (Openai_lwt.Client.with_ ~retry:no_retry client)
        op)
    transcription_op transcription_event transcription;
  section "image_stream"
    (fun ~on_event op ->
      Openai_lwt.image_stream ~on_event
        (Openai_lwt.Client.with_ ~retry:no_retry client)
        op)
    image_op image_event images;
  section "image_edit_stream"
    (fun ~on_event op ->
      Openai_lwt.image_edit_stream ~on_event
        (Openai_lwt.Client.with_ ~retry:no_retry client)
        op)
    image_edit_op image_edit_event images;
  section ~cases:agent_cases "agent_session_stream"
    (fun ~on_event op ->
      Openai_lwt.agent_session_stream ~on_event
        (Openai_lwt.Client.with_ ~retry:no_retry client)
        op)
    agent_op agent_event session;
  Printf.printf "open: %s\n%!"
    (Lwt_main.run (Openai_lwt.run client last_agent_stream_op));
  print_endline "upload_in_parts";
  Lwt_main.run (Lwt_list.iter_s (upload client) upload_cases)
