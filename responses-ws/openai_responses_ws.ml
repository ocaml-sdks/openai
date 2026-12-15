module R = struct
  include Openapi_runtime
  include Openapi_runner
end

module A = Openai_api.Responses

type client_event = A.Responses_client_event.case

type event =
  | Stream of A.Response_stream_event.case
  | Error of A.Response_ws_error.t
  | Steer_accepted of A.Response_steer_accepted_event.t
  | Steer_pending of A.Response_steer_pending_event.t
  | Steer_failed of A.Response_steer_failed_event.t

type server_event = { stream_id : string option; event : event }

let url ?base_url () = Openai_realtime.websocket_url ?base_url "/responses"

let encode e =
  match
    Jsont_bytesrw.encode_string A.Responses_client_event.jsont
      (A.Responses_client_event.make ~type_:e ())
  with
  | Ok s -> s
  | Error e -> invalid_arg ("Openai_responses_ws.encode: " ^ e)

let unexpected s reason =
  let body =
    if String.length s > R.max_error_body then String.sub s 0 R.max_error_body
    else s
  in
  R.Error (R.Unexpected { status = 101; reason; body })

(* The members that say which event it is, and its lane. *)
let head =
  Jsont.Object.map (fun t s -> (t, s))
  |> Jsont.Object.mem "type" Jsont.string ~dec_absent:""
  |> Jsont.Object.opt_mem "stream_id" Jsont.string
  |> Jsont.Object.skip_unknown |> Jsont.Object.finish

let decode s =
  let ( let* ) r f =
    match r with
    | Ok v -> f v
    | Error e ->
        raise (unexpected s ("not a Responses event: " ^ R.json_error e))
  in
  let* json = Jsont_bytesrw.decode_string' Jsont.json s in
  let* typ, stream_id = Jsont.Json.decode' head json in
  let as_ jsont f =
    let* v = Jsont.Json.decode' jsont json in
    f v
  in
  let event =
    match typ with
    | "error" -> as_ A.Response_ws_error.jsont (fun e -> Error e)
    | "response.steer.accepted" ->
        as_ A.Response_steer_accepted_event.jsont (fun e -> Steer_accepted e)
    | "response.steer.pending" ->
        as_ A.Response_steer_pending_event.jsont (fun e -> Steer_pending e)
    | "response.steer.failed" ->
        as_ A.Response_steer_failed_event.jsont (fun e -> Steer_failed e)
    | _ ->
        as_ A.Response_stream_event.jsont
          (fun (e : A.Response_stream_event.t) -> Stream e.type_)
  in
  { stream_id; event }
