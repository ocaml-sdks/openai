(* The Live API's events, without I/O: for each of its three WebSockets,
   each example that the specification gives for a server event decodes
   to its own case, not to [Other]; each example of a client event
   decodes, and encodes again to the same JSON. The specification is the
   first argument. *)

module L = Openai_api.Live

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

(* The schemas of a union, in order, and each one's example, as text. *)
let examples spec union =
  match get [ "components"; "schemas"; union; "oneOf" ] spec with
  | Jsont.Array (l, _) ->
      List.map
        (fun r ->
          let name =
            match get [ "$ref" ] r with
            | Jsont.String (r, _) ->
                String.sub r
                  (String.rindex r '/' + 1)
                  (String.length r - String.rindex r '/' - 1)
            | _ -> failwith "not a reference"
          in
          let example =
            match
              get [ "components"; "schemas"; name; "x-oaiMeta"; "example" ] spec
            with
            | Jsont.String (s, _) -> s
            | j -> text j
          in
          (name, example))
        l
  | _ -> failwith "not a union"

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
  let server title union decode is_other =
    let l = examples spec union in
    List.iter
      (fun (name, example) ->
        report name
          (match decode example with
          | e -> not (is_other e)
          | exception Openapi_runner.Error _ -> false))
      l;
    Printf.printf "%s: %d server events\n" title (List.length l)
  in
  (* Decoded, encoded, and decoded again: the same JSON, in the codec's
     order, with the example's type. *)
  let client title union jsont case encode is_other =
    let l = examples spec union in
    List.iter
      (fun (name, example) ->
        report name
          (match Jsont_bytesrw.decode_string jsont example with
          | Error _ -> false
          | Ok v when is_other (case v) -> false
          | Ok v ->
              let again = encode (case v) in
              let v' =
                Result.get_ok (Jsont_bytesrw.decode_string jsont again)
              in
              text (json again) = text (json (encode (case v')))
              && text (get [ "type" ] (json again))
                 = text (get [ "type" ] (json example))))
      l;
    Printf.printf "%s: %d client events\n" title (List.length l)
  in
  server "primary" "LiveServerEvent-2" Openai_live.Primary.decode (function
    | L.Live_server_event.Other _ -> true
    | _ -> false);
  client "primary" "LiveClientEvent" L.Live_client_event.jsont
    (fun (v : L.Live_client_event.t) -> v.type_)
    Openai_live.Primary.encode
    (function L.Live_client_event.Other _ -> true | _ -> false);
  server "sideband" "LiveSidebandServerEvent" Openai_live.Sideband.decode
    (function
    | L.Live_sideband_server_event.Other _ -> true
    | _ -> false);
  client "sideband" "LiveSidebandClientEvent" L.Live_sideband_client_event.jsont
    (fun (v : L.Live_sideband_client_event.t) -> v.type_)
    Openai_live.Sideband.encode
    (function L.Live_sideband_client_event.Other _ -> true | _ -> false);
  client "fork" "LiveForkClientEvent" L.Live_fork_client_event.jsont
    (fun (v : L.Live_fork_client_event.t) -> v.type_)
    Openai_live.Fork.encode
    (function L.Live_fork_client_event.Other _ -> true | _ -> false);
  Printf.printf "%d failures\n" !failed;
  print_endline "== URLs";
  List.iter print_endline
    [
      Openai_live.Primary.url ();
      Openai_live.Sideband.url ~session_id:"live_123" ();
      Openai_live.Sideband.url ~graceful_close:true ~session_id:"live_123" ();
      Openai_live.Fork.url ~base_url:"http://localhost:8080/v1/"
        ~session_id:"live 1/2" ();
    ]
