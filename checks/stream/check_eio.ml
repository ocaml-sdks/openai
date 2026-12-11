(* checks/stream with Openai_eio. *)

open Common

let run name f items print =
  match f () with
  | r -> line name !items (print r)
  | exception Openai_eio.Error e -> line name !items (error e)

let () =
  Eio_main.run @@ fun env ->
  let conn =
    Openapi_eio.make ~net:(Eio.Stdenv.net env) ~clock:(Eio.Stdenv.clock env) ()
  in
  let client = Openai_eio.Client.from_env conn in
  print_endline "chat_stream";
  List.iter
    (fun name ->
      let items = ref [] in
      let on_chunk c = items := piece c :: !items in
      run name
        (fun () ->
          Openai_eio.chat_stream ~retry:Openai_eio.no_retry ~on_chunk client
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
          Openai_eio.responses_stream ~retry:Openai_eio.no_retry ~on_event
            client (responses_op name))
        items response)
    cases
