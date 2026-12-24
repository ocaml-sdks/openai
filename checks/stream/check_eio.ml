(* checks/stream with Openai_eio. *)

open Common

let run name f items print =
  match f () with
  | r -> line name !items (print r)
  | exception Openai_eio.Error e -> line name !items (error e)

let section ?(cases = cases) title stream op on_event result =
  print_endline title;
  List.iter
    (fun name ->
      let items = ref [] in
      let on_event e = items := on_event e :: !items in
      run name (fun () -> stream ~on_event (op name)) items result)
    cases

let upload client (name, filename, short) =
  let read = reader ~short in
  let result =
    match
      Openai_eio.upload_in_parts ~part_size:8 client (upload_request filename)
        read
    with
    | u -> uploaded u
    | exception Openai_eio.Error e -> error e
    | exception Invalid_argument m -> invalid m
  in
  upload_line name result (Openai_eio.run client last_upload_op)

let () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let conn =
    Openapi_eio.make ~sw ~net:(Eio.Stdenv.net env) ~clock:(Eio.Stdenv.clock env)
      ()
  in
  let client = Openai_eio.Client.from_env conn in
  print_endline "chat_stream";
  List.iter
    (fun name ->
      let items = ref [] in
      let on_chunk c = items := piece c :: !items in
      run name
        (fun () ->
          Openai_eio.chat_stream ~on_chunk
            (Openai_eio.Client.with_ ~retry:Openai_eio.no_retry client)
            (chat_op name))
        items completion)
    cases;
  print_endline "responses_stream";
  List.iter
    (fun name ->
      let items = ref [] in
      let on_event e = items := event e :: !items in
      run name
        (fun () ->
          Openai_eio.responses_stream ~on_event
            (Openai_eio.Client.with_ ~retry:Openai_eio.no_retry client)
            (responses_op name))
        items response)
    cases;
  let no_retry = Openai_eio.no_retry in
  section "speech_stream"
    (fun ~on_event op ->
      Openai_eio.speech_stream ~on_event
        (Openai_eio.Client.with_ ~retry:no_retry client)
        op)
    speech_op speech_event audio;
  section "transcription_stream"
    (fun ~on_event op ->
      Openai_eio.transcription_stream ~on_event
        (Openai_eio.Client.with_ ~retry:no_retry client)
        op)
    transcription_op transcription_event transcription;
  section "image_stream"
    (fun ~on_event op ->
      Openai_eio.image_stream ~on_event
        (Openai_eio.Client.with_ ~retry:no_retry client)
        op)
    image_op image_event images;
  section "image_edit_stream"
    (fun ~on_event op ->
      Openai_eio.image_edit_stream ~on_event
        (Openai_eio.Client.with_ ~retry:no_retry client)
        op)
    image_edit_op image_edit_event images;
  section ~cases:agent_cases "agent_session_stream"
    (fun ~on_event op ->
      Openai_eio.agent_session_stream ~on_event
        (Openai_eio.Client.with_ ~retry:no_retry client)
        op)
    agent_op agent_event session;
  Printf.printf "open: %s\n%!" (Openai_eio.run client last_agent_stream_op);
  print_endline "upload_in_parts";
  List.iter (upload client) upload_cases
