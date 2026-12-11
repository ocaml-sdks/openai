(* checks/stream with Openai_lwt and libcurl. *)

open Common

let run name f items print =
  Lwt.catch
    (fun () -> Lwt.map (fun r -> line name !items (print r)) (f ()))
    (function
      | Openai_lwt.Error e -> Lwt.return (line name !items (error e))
      | e -> Lwt.fail e)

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
             Openai_lwt.chat_stream ~retry:Openai_lwt.no_retry ~on_chunk client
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
             Openai_lwt.responses_stream ~retry:Openai_lwt.no_retry ~on_event
               client (responses_op name))
           items response)
       cases)
