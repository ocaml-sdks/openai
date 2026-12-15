(* What the Realtime checks share: the request, the events' names, and
   the type of an event that does not decode. *)

module E = Openai_api.Realtime

let model =
  if Array.length Sys.argv > 1 then Sys.argv.(1) else "gpt-realtime-mini"

(* A text answer of at most 50 tokens. *)
let hello : Openai_realtime.client_event =
  Response_create
    (E.Realtime_client_event_response_create.make
       ~response:
         (E.Realtime_response_create_params.make ~output_modalities:[ Text ]
            ~max_output_tokens:(Int 50) ~instructions:"Say hello in five words."
            ())
       ())

let name : Openai_realtime.server_event -> string = function
  | Session_created _ -> "session.created"
  | Response_created _ -> "response.created"
  | Response_output_text_delta _ -> "response.output_text.delta"
  | Response_done _ -> "response.done"
  | Error _ -> "error"
  | Other _ -> "other"
  | _ -> "another known event"

(* The [type] of an event that does not decode. *)
let event_type body =
  let typ =
    Jsont.Object.map Fun.id
    |> Jsont.Object.mem "type" Jsont.string ~dec_absent:"(none)"
    |> Jsont.Object.skip_unknown |> Jsont.Object.finish
  in
  match Jsont_bytesrw.decode_string typ body with
  | Ok t -> t
  | Error _ -> "(not JSON)"

let usage (d : E.Realtime_server_event_response_done.t) =
  match d.response.usage with
  | Some u ->
      let i = Option.value ~default:(-1) in
      Printf.printf "tokens: %d in, %d out\n" (i u.input_tokens)
        (i u.output_tokens)
  | None -> print_endline "no usage"
