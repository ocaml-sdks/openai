(* The Realtime API's events, without I/O: each example that the
   specification gives for a server event decodes to its own case, not
   to [Other]; each example of a client event decodes, and encodes to
   the same JSON. The specification is the first argument. An example
   that is not JSON is left out. *)

module C = Openai_api.Realtime.Realtime_client_event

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

let string = function Jsont.String (s, _) -> s | _ -> failwith "not a string"

(* The schemas of a union, in order, and each one's example. *)
let examples spec union =
  match get [ "components"; "schemas"; union; "anyOf" ] spec with
  | Jsont.Array (l, _) ->
      List.map
        (fun r ->
          let name =
            let r = string (get [ "$ref" ] r) in
            String.sub r
              (String.rindex r '/' + 1)
              (String.length r - String.rindex r '/' - 1)
          in
          ( name,
            string
              (get
                 [ "components"; "schemas"; name; "x-oaiMeta"; "example" ]
                 spec) ))
        l
  | _ -> failwith "not a union"

let equal a b =
  Result.get_ok (Jsont_bytesrw.encode_string Jsont.json a)
  = Result.get_ok (Jsont_bytesrw.encode_string Jsont.json b)

let () =
  let spec =
    json (In_channel.with_open_bin Sys.argv.(1) In_channel.input_all)
  in
  let failed = ref 0 in
  let report name ok =
    if not ok then (
      incr failed;
      Printf.printf "  %s: fails\n" name)
  in
  (* Some examples are not JSON: comments, or several events. *)
  let examples spec union =
    List.filter
      (fun (name, example) ->
        match Jsont_bytesrw.decode_string Jsont.json example with
        | Ok _ -> true
        | Error _ ->
            Printf.printf "  %s: its example is not JSON\n" name;
            false)
      (examples spec union)
  in
  print_endline "== the server's events";
  let server = examples spec "RealtimeServerEvent" in
  List.iter
    (fun (name, example) ->
      report name
        (match Openai_realtime.decode example with
        | Other _ -> false
        | _ -> true
        | exception Openapi_runner.Error _ -> false))
    server;
  print_endline "== the client's events";
  let client = examples spec "RealtimeClientEvent" in
  List.iter
    (fun (name, example) ->
      report name
        (match Jsont_bytesrw.decode_string C.jsont example with
        | Ok { type_ = Other _ } | Error _ -> false
        | Ok { type_ } ->
            (* The JSON of the example, but in the codec's order: what
               the encoder writes. *)
            let again = json (Openai_realtime.encode type_) in
            let decoded =
              Result.get_ok
                (Jsont_bytesrw.decode_string C.jsont
                   (Openai_realtime.encode type_))
            in
            (* Not [=]: decoded JSON holds where it was read. *)
            equal again (json (Openai_realtime.encode decoded.type_))
            && equal (get [ "type" ] again) (get [ "type" ] (json example))))
    client;
  Printf.printf "%d server events, %d client events, %d failures\n"
    (List.length server) (List.length client) !failed
