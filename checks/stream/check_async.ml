(* checks/stream with Openai_async. *)

open Async
open Common

let run name f items print =
  Monitor.try_with ~extract_exn:true f >>| function
  | Ok r -> line name !items (print r)
  | Error (Openai_async.Error e) -> line name !items (error e)
  | Error e -> raise e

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
          Openai_async.chat_stream ~retry:Openai_async.no_retry ~on_chunk client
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
          Openai_async.responses_stream ~retry:Openai_async.no_retry ~on_event
            client (responses_op name))
        items response)

let () = Thread_safe.block_on_async_exn main
