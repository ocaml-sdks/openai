(* responses_ws_check: two turns of the Responses API over one WebSocket,
   with Lwt, with the key in OPENAI_API_KEY and the model in
   OPENAI_CHECK_MODEL (gpt-6.3-astra by default): the second follows the
   first by its previous_response_id, with store set to false, so that
   the connection, not OpenAI's storage, keeps the first. It prints each
   answer, its usage, and the events seen. Billed: a few hundred
   tokens. *)

module A = Openai_api.Responses
module S = Openai_websocket_lwt

let ( let* ) = Lwt.bind

let model =
  Option.value (Sys.getenv_opt "OPENAI_CHECK_MODEL") ~default:"gpt-6.3-astra"

let create ?previous_response_id text : Openai_responses_ws.client_event =
  Response_create
    (A.Responses_client_event_response_create.make ?previous_response_id
       ~model:(String model) ~input:(Text_input text) ~store:false
       ~max_output_tokens:50 ())

let seen = Hashtbl.create 8

let note name =
  if not (Hashtbl.mem seen name) then (
    Hashtbl.add seen name ();
    Printf.printf "event: %s\n%!" name)

(* The events of one response, until it ends: its ID. *)
let turn s text ?previous_response_id () =
  let* () = S.send s (create ?previous_response_id text) in
  let answer = Buffer.create 64 in
  let rec read () =
    let* e = S.receive s in
    match e with
    | None -> Lwt.fail_with "the connection ended"
    | Some
        { Openai_responses_ws.event = Stream (Response_output_text_delta d); _ }
      ->
        note "response.output_text.delta";
        Buffer.add_string answer d.delta;
        read ()
    | Some { event = Stream (Response_completed c); _ } ->
        note "response.completed";
        Printf.printf "answer: %s\n" (Buffer.contents answer);
        (match c.response.usage with
        | Some u ->
            Printf.printf "tokens: %d in, %d out\n%!" u.input_tokens
              u.output_tokens
        | None -> print_endline "no usage");
        Lwt.return c.response.id
    | Some { event = Stream (Response_failed _ | Response_incomplete _); _ } ->
        Lwt.fail_with "the response failed or is incomplete"
    | Some { event = Error e; _ } ->
        Lwt.fail_with
          (Printf.sprintf
             "error event: status %s, type %s, code %s, param %s: %s"
             (Option.fold ~none:"-" ~some:string_of_int e.status)
             e.error.type_
             (Option.value e.error.code ~default:"-")
             (Option.value e.error.param ~default:"-")
             e.error.message)
    | Some { event = Stream (Response_created _); _ } ->
        note "response.created";
        read ()
    | Some _ ->
        note "another event";
        read ()
  in
  read ()

let () =
  Printf.printf "model: %s\n%!" model;
  Lwt_main.run
    (Lwt.catch
       (fun () ->
         let* s = S.Responses.connect (Openai_lwt.Client.from_env ()) in
         let* id = turn s "Name three colours, in one line." () in
         let* _ =
           turn s "The same three, in French." ~previous_response_id:id ()
         in
         let* () = S.close s in
         let* e = S.receive s in
         print_endline
           (if e = None then "closed" else "an event after the close");
         Lwt.return ())
       (function
         | Openapi_runner.Error e ->
             Format.printf "error: %a@." Openapi_runner.pp_error e;
             Lwt.return ()
         | Failure m ->
             print_endline m;
             Lwt.return ()
         | e -> Lwt.fail e))
