(* stream_check: a short chat completion and a short response, streamed,
   with the key in OPENAI_API_KEY and the model in OPENAI_CHECK_MODEL
   (gpt-4.1-mini by default). Billed: a few hundred tokens. *)

module A = Openai_api

let ( let* ) = Lwt.bind

let model =
  Option.value (Sys.getenv_opt "OPENAI_CHECK_MODEL") ~default:"gpt-4.1-mini"

let report name f =
  Lwt.catch f (function
    | Openai_lwt.Error e ->
        Lwt.return
          (Format.printf "%s: error: %a@." name Openapi_runner.pp_error e)
    | e -> Lwt.fail e)

let () =
  let client = Openai_lwt.Client.from_env () in
  Lwt_main.run
    (let* () =
       report "chat_stream" (fun () ->
           let chunks = ref 0 in
           let user =
             A.Chat.Chat_completion_request_user_message.make
               ~content:(Text_content "Count from 1 to 5.") ()
           in
           let* c =
             Openai_lwt.chat_stream client
               ~on_chunk:(fun _ ->
                 incr chunks;
                 Lwt.return_unit)
               (A.Chat.create_completion
                  ~body:
                    (A.Chat.Create_chat_completion_request.make ~model
                       ~stream:true ~max_completion_tokens:50
                       ~stream_options:
                         (A.Chat.Chat_completion_stream_options.make
                            ~include_usage:true ())
                       ~messages:
                         [
                           A.Chat.Chat_completion_request_message.make
                             ~role:(User user) ();
                         ]
                       ())
                  ())
           in
           (match c.choices with
           | ch :: _ ->
               Printf.printf "chat_stream: %d chunks, %S, %s, %s\n%!" !chunks
                 (Option.value ch.message.content ~default:"")
                 (A.Chat
                  .Create_chat_completion_response_choices_item_finish_reason
                  .to_string ch.finish_reason)
                 (match c.usage with
                 | Some u -> Printf.sprintf "%d tokens" u.total_tokens
                 | None -> "no usage")
           | [] -> print_endline "chat_stream: no choice");
           Lwt.return_unit)
     in
     report "responses_stream" (fun () ->
         let deltas = ref 0 and events = ref 0 in
         let* r =
           Openai_lwt.responses_stream client
             ~on_event:(fun (e : A.Responses.Response_stream_event.t) ->
               incr events;
               (match e.type_ with
               | Response_output_text_delta _ -> incr deltas
               | _ -> ());
               Lwt.return_unit)
             (A.Responses.create
                ~body:
                  (A.Responses.Create_response.make ~model:(String model)
                     ~input:(Text_input "Name three colours.")
                     ~max_output_tokens:50 ~stream:true ())
                ())
         in
         Printf.printf
           "responses_stream: %d events, %d text deltas, status %s\n%!" !events
           !deltas
           (match r.status with
           | Some s -> A.Responses.Response_status.to_string s
           | None -> "none");
         Lwt.return_unit))
