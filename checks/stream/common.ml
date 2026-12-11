(* The cases of checks/stream, the same for each runner: the requests,
   and how to print what comes back. *)

module A = Openai_api

let cases = [ "stream"; "error"; "cut"; "whole"; "unavailable" ]

let chat_op model =
  A.Chat.create_completion
    ~body:
      (A.Chat.Create_chat_completion_request.make ~model
         ~stream:(model <> "whole")
         ~messages:
           [
             A.Chat.Chat_completion_request_message.make
               ~role:
                 (User
                    (A.Chat.Chat_completion_request_user_message.make
                       ~content:(Text_content "Hi") ()))
               ();
           ]
         ())
    ()

let responses_op model =
  A.Responses.create
    ~body:
      (A.Responses.Create_response.make ~model:(String model)
         ~input:(Text_input "Hi") ~stream:(model <> "whole") ())
    ()

let piece (c : A.Chat.Create_chat_completion_stream_response.t) =
  match c.choices with
  | { delta = { content = Some t; _ }; _ } :: _ -> Printf.sprintf "%S" t
  | [] -> "usage"
  | _ -> "chunk"

let completion (c : A.Chat.Create_chat_completion_response.t) =
  match c.choices with
  | ch :: _ ->
      Printf.sprintf "%S, %s, %s"
        (Option.value ch.message.content ~default:"")
        (A.Chat.Create_chat_completion_response_choices_item_finish_reason
         .to_string ch.finish_reason)
        (match c.usage with
        | Some u -> Printf.sprintf "%d tokens" u.total_tokens
        | None -> "no usage")
  | [] -> "no choice"

let event (e : A.Responses.Response_stream_event.t) =
  match e.type_ with
  | Response_created _ -> "created"
  | Response_output_text_delta d -> Printf.sprintf "%S" d.delta
  | Response_completed _ -> "completed"
  | Other _ -> "other"
  | _ -> "event"

let response (r : A.Responses.Response.t) =
  let text =
    List.concat_map
      (fun (item : A.Responses.Output_item.t) ->
        match item.type_ with
        | Message m ->
            List.filter_map
              (function
                | { A.Responses.Output_message_content.type_ = Output_text t }
                  ->
                    Some t.text
                | _ -> None)
              m.content
        | _ -> [])
      r.output
  in
  Printf.sprintf "%S, %s" (String.concat "" text)
    (match r.status with
    | Some s -> A.Responses.Response_status.to_string s
    | None -> "no status")

(* An error, without the decoder's own words. *)
let error (e : Openapi_runner.error) =
  match e with
  | Status { status; kind; message; _ } ->
      Printf.sprintf "error: %d %s: %s" status
        (Option.value kind ~default:"?")
        message
  | Unexpected { reason; _ } -> "error: unexpected: " ^ reason
  | e -> Format.asprintf "error: %a" Openapi_runner.pp_error e

let line name items result =
  Printf.printf "%-12s %s -> %s\n%!" name
    (String.concat " " (List.rev items))
    result
