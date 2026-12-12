(* checks/stream with Openai_async. *)

open Async
open Common

let run name f items print =
  Monitor.try_with ~extract_exn:true f >>| function
  | Ok r -> line name !items (print r)
  | Error (Openai_async.Error e) -> line name !items (error e)
  | Error e -> raise e

let section ?(cases = cases) title stream op on_event result =
  print_endline title;
  Deferred.List.iter ~how:`Sequential cases ~f:(fun name ->
      let items = ref [] in
      let on_event e =
        items := on_event e :: !items;
        return ()
      in
      run name (fun () -> stream ~on_event (op name)) items result)

let upload client (name, filename, short) =
  let read = reader ~short in
  Monitor.try_with ~extract_exn:true (fun () ->
      Openai_async.upload_in_parts ~part_size:8 client (upload_request filename)
        (fun n -> return (read n)))
  >>= fun r ->
  let result =
    match r with
    | Ok u -> uploaded u
    | Error (Openai_async.Error e) -> error e
    | Error (Invalid_argument m) -> invalid m
    | Error e -> raise e
  in
  Openai_async.run client last_upload_op >>| upload_line name result

let main () =
  let client = Openai_async.Client.from_env () in
  print_endline "chat_stream";
  Deferred.List.iter ~how:`Sequential cases ~f:(fun name ->
      let items = ref [] in
      let on_chunk c =
        items := piece c :: !items;
        return ()
      in
      run name
        (fun () ->
          Openai_async.chat_stream ~on_chunk
            (Openai_async.Client.with_ ~retry:Openai_async.no_retry client)
            (chat_op name))
        items completion)
  >>= fun () ->
  print_endline "responses_stream";
  Deferred.List.iter ~how:`Sequential cases ~f:(fun name ->
      let items = ref [] in
      let on_event e =
        items := event e :: !items;
        return ()
      in
      run name
        (fun () ->
          Openai_async.responses_stream ~on_event
            (Openai_async.Client.with_ ~retry:Openai_async.no_retry client)
            (responses_op name))
        items response)
  >>= fun () ->
  let no_retry = Openai_async.no_retry in
  section "speech_stream"
    (fun ~on_event op ->
      Openai_async.speech_stream ~on_event
        (Openai_async.Client.with_ ~retry:no_retry client)
        op)
    speech_op speech_event audio
  >>= fun () ->
  section "transcription_stream"
    (fun ~on_event op ->
      Openai_async.transcription_stream ~on_event
        (Openai_async.Client.with_ ~retry:no_retry client)
        op)
    transcription_op transcription_event transcription
  >>= fun () ->
  section "image_stream"
    (fun ~on_event op ->
      Openai_async.image_stream ~on_event
        (Openai_async.Client.with_ ~retry:no_retry client)
        op)
    image_op image_event images
  >>= fun () ->
  section "image_edit_stream"
    (fun ~on_event op ->
      Openai_async.image_edit_stream ~on_event
        (Openai_async.Client.with_ ~retry:no_retry client)
        op)
    image_edit_op image_edit_event images
  >>= fun () ->
  section ~cases:agent_cases "agent_session_stream"
    (fun ~on_event op ->
      Openai_async.agent_session_stream ~on_event
        (Openai_async.Client.with_ ~retry:no_retry client)
        op)
    agent_op agent_event session
  >>= fun () ->
  Openai_async.run client last_agent_stream_op >>= fun s ->
  Stdlib.Printf.printf "open: %s\n%!" s;
  print_endline "upload_in_parts";
  Deferred.List.iter ~how:`Sequential upload_cases ~f:(upload client)

let () = Thread_safe.block_on_async_exn main
