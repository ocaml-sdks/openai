module R = struct
  include Openapi_runtime
  include Openapi_runner
end

module L = Openai_api.Live

let encode name jsont v =
  match Jsont_bytesrw.encode_string jsont v with
  | Ok s -> s
  | Error e -> invalid_arg (Printf.sprintf "Openai_live.%s.encode: %s" name e)

let decode jsont s =
  match Jsont_bytesrw.decode_string' jsont s with
  | Ok v -> v
  | Error e ->
      let reason = "not a Live event: " ^ R.json_error e in
      let body =
        if String.length s > R.max_error_body then
          String.sub s 0 R.max_error_body
        else s
      in
      raise (R.Error (R.Unexpected { status = 101; reason; body }))

let session_path session_id =
  "/live/sessions/" ^ Openai_realtime.query_value session_id

module Primary = struct
  type client_event = L.Live_client_event.case
  type server_event = L.Live_server_event.case

  let url ?base_url () =
    Openai_realtime.websocket_url ?base_url "/live/sessions"

  let encode e =
    encode "Primary" L.Live_client_event.jsont
      (L.Live_client_event.make ~type_:e ())

  let decode s =
    (decode L.Live_server_event.jsont s : L.Live_server_event.t).type_
end

module Sideband = struct
  type client_event = L.Live_sideband_client_event.case
  type server_event = L.Live_sideband_server_event.case

  let url ?base_url ?graceful_close ~session_id () =
    Openai_realtime.websocket_url ?base_url
      (session_path session_id ^ "/attach"
      ^
      match graceful_close with
      | None -> ""
      | Some b -> "?graceful_close=" ^ string_of_bool b)

  let encode e =
    encode "Sideband" L.Live_sideband_client_event.jsont
      (L.Live_sideband_client_event.make ~type_:e ())

  let decode s =
    (decode L.Live_sideband_server_event.jsont s
      : L.Live_sideband_server_event.t)
      .type_
end

module Fork = struct
  type client_event = L.Live_fork_client_event.case
  type server_event = Primary.server_event

  let url ?base_url ~session_id () =
    Openai_realtime.websocket_url ?base_url (session_path session_id ^ "/fork")

  let encode e =
    encode "Fork" L.Live_fork_client_event.jsont
      (L.Live_fork_client_event.make ~type_:e ())

  let decode = Primary.decode
end
