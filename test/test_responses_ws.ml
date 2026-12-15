(* The Responses API's events over WebSocket, without I/O: each example
   that the specification gives for a server event, with a [stream_id]
   added when it has none, decodes to its own case with that lane; each
   example of a client event decodes, and encodes again to the same
   JSON. The specification is the first argument. Events without an
   example are counted. *)

module A = Openai_api.Responses

let json s =
  match Jsont_bytesrw.decode_string Jsont.json s with
  | Ok j -> j
  | Error e -> failwith e

let mem k = function
  | Jsont.Object (mems, _) -> Option.map snd (Jsont.Json.find_mem k mems)
  | _ -> None

let get path j =
  List.fold_left
    (fun j k ->
      match Option.bind j (mem k) with
      | Some v -> Some v
      | None -> failwith ("no " ^ k))
    (Some j) path
  |> Option.get

let text j = Result.get_ok (Jsont_bytesrw.encode_string Jsont.json j)

let name_of_ref r =
  match get [ "$ref" ] r with
  | Jsont.String (r, _) ->
      String.sub r
        (String.rindex r '/' + 1)
        (String.length r - String.rindex r '/' - 1)
  | _ -> failwith "not a reference"

let example spec name =
  match mem "x-oaiMeta" (get [ "components"; "schemas"; name ] spec) with
  | Some m -> (
      match mem "example" m with
      | Some (Jsont.String (s, _)) -> Some (json s)
      | Some j -> Some j
      | None -> None)
  | None -> None

let members spec union =
  match get [ "components"; "schemas"; union; "anyOf" ] spec with
  | Jsont.Array (l, _) ->
      List.map
        (fun r ->
          match mem "$ref" r with
          | Some _ -> name_of_ref r
          | None -> (
              (* The stream's event, with the lane. *)
              match get [ "allOf" ] r with
              | Jsont.Array (parts, _) ->
                  name_of_ref (List.find (fun p -> mem "$ref" p <> None) parts)
              | _ -> failwith "not allOf"))
        l
  | _ -> failwith "not a union"

let with_stream_id = function
  | Jsont.Object (mems, m) when Jsont.Json.find_mem "stream_id" mems = None ->
      Jsont.Object
        ((Jsont.Json.name "stream_id", Jsont.Json.string "lane_1") :: mems, m)
  | j -> j

let () =
  let spec =
    json (In_channel.with_open_bin Sys.argv.(1) In_channel.input_all)
  in
  let failed = ref 0 and missing = ref 0 and checked = ref 0 in
  let report name ok =
    if not ok then (
      incr failed;
      Printf.printf "  %s: fails\n" name)
  in
  List.iter
    (fun name ->
      match example spec name with
      | None -> incr missing
      | Some j ->
          incr checked;
          let j = with_stream_id j in
          let lane =
            match mem "stream_id" j with
            | Some (Jsont.String (s, _)) -> Some s
            | _ -> None
          in
          report name
            (match Openai_responses_ws.decode (text j) with
            | { event = Stream (Other _); _ } -> false
            | { stream_id; _ } -> stream_id = lane
            | exception Openapi_runner.Error _ -> false))
    (members spec "ResponsesServerEvent");
  Printf.printf "server: %d events, %d without an example\n" !checked !missing;
  let clients = members spec "ResponsesClientEvent" in
  List.iter
    (fun name ->
      match example spec name with
      | None -> report name false
      | Some j ->
          report name
            (match
               Jsont_bytesrw.decode_string A.Responses_client_event.jsont
                 (text j)
             with
            | Error _ | Ok { type_ = Other _ } -> false
            | Ok { type_ } ->
                let again = Openai_responses_ws.encode type_ in
                let v =
                  Result.get_ok
                    (Jsont_bytesrw.decode_string A.Responses_client_event.jsont
                       again)
                in
                text (json again)
                = text (json (Openai_responses_ws.encode v.type_))
                && text (get [ "type" ] (json again)) = text (get [ "type" ] j)))
    clients;
  Printf.printf "client: %d events\n" (List.length clients);
  Printf.printf "%d failures\n" !failed;
  print_endline (Openai_responses_ws.url ())
