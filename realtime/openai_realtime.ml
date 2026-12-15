module R = struct
  include Openapi_runtime
  include Openapi_runner
end

module Client_event = Openai_api.Realtime.Realtime_client_event
module Server_event = Openai_api.Realtime.Realtime_server_event

type client_event = Client_event.case
type server_event = Server_event.case

let default_base_url = "https://api.openai.com/v1"

(* A query value: letters, digits and -._~ as they are, the rest
   percent-encoded. *)
let query_value s =
  let b = Buffer.create (String.length s) in
  String.iter
    (fun c ->
      match c with
      | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '-' | '.' | '_' | '~' ->
          Buffer.add_char b c
      | c -> Printf.bprintf b "%%%02X" (Char.code c))
    s;
  Buffer.contents b

let ws_url ~fn ?(base_url = default_base_url) path =
  let scheme, rest =
    match String.index_opt base_url ':' with
    | Some i ->
        ( String.lowercase_ascii (String.sub base_url 0 i),
          String.sub base_url i (String.length base_url - i) )
    | None -> ("", base_url)
  in
  let scheme =
    match scheme with
    | "https" -> "wss"
    | "http" -> "ws"
    | _ -> invalid_arg (fn ^ ": not an HTTP URL: " ^ base_url)
  in
  let rest =
    if String.ends_with ~suffix:"/" rest then
      String.sub rest 0 (String.length rest - 1)
    else rest
  in
  scheme ^ rest ^ path

let websocket_url = ws_url ~fn:"Openai_realtime.websocket_url"

let url ?base_url ~model () =
  ws_url ~fn:"Openai_realtime.url" ?base_url
    ("/realtime?model=" ^ query_value model)

let headers : R.auth -> _ = function
  | Token t -> [ ("Authorization", "Bearer " ^ t) ]
  | Headers h -> h

let encode e =
  match
    Jsont_bytesrw.encode_string Client_event.jsont
      (Client_event.make ~type_:e ())
  with
  | Ok s -> s
  | Error e -> invalid_arg ("Openai_realtime.encode: " ^ e)

let decode s =
  match Jsont_bytesrw.decode_string' Server_event.jsont s with
  | Ok (e : Server_event.t) -> e.type_
  | Error e ->
      let reason = "not a Realtime event: " ^ R.json_error e in
      let body =
        if String.length s > R.max_error_body then
          String.sub s 0 R.max_error_body
        else s
      in
      raise (R.Error (R.Unexpected { status = 101; reason; body }))
