(* openai-gen SPEC OUTDIR: the library openai_api, the OpenAI API, from
   its OpenAPI specification (gen/spec/openai.json). *)

open Openapi_gen

let str k = function
  | `Assoc kv -> (
      match List.assoc_opt k kv with Some (`String s) -> Some s | _ -> None)
  | _ -> None

(* Function names. Most operationIds name the operation in words
   (createChatCompletion, list-project-users), which openapi-gen's default
   makes a name of. Some run their words together
   (Listtheexternalkeyconfigsregisteredontheuser'sorganization,
   Getinputtokencounts): their name comes from the method and the path
   instead, as list_external_keys or retrieve_project_spend_limit. *)

(* The words of an operationId, split at capitals, hyphens and
   underscores. *)
let words id =
  let b = Buffer.create 16 and acc = ref [] in
  let flush () =
    if Buffer.length b > 0 then acc := Buffer.contents b :: !acc;
    Buffer.clear b
  in
  String.iteri
    (fun i c ->
      match c with
      | '-' | '_' | ' ' -> flush ()
      | 'A' .. 'Z'
        when i > 0
             && not (match id.[i - 1] with 'A' .. 'Z' -> true | _ -> false) ->
          flush ();
          Buffer.add_char b c
      | _ -> Buffer.add_char b c)
    id;
  flush ();
  List.rev !acc

(* Words run together: a long word, or a single capitalised one
   (Getsafetycase). *)
let run_together id =
  let ws = words id in
  List.exists (fun w -> String.length w > 14) ws
  ||
  match ws with
  | [ w ] -> String.length w > 1 && w.[0] >= 'A' && w.[0] <= 'Z'
  | _ -> false

let singular w =
  let n = String.length w in
  if String.ends_with ~suffix:"ies" w then String.sub w 0 (n - 3) ^ "y"
  else if String.ends_with ~suffix:"sses" w || String.ends_with ~suffix:"xes" w
  then String.sub w 0 (n - 2)
  else if n > 1 && w.[n - 1] = 's' && not (String.ends_with ~suffix:"ss" w) then
    String.sub w 0 (n - 1)
  else w

let is_param s = String.length s > 0 && s.[0] = '{'

(* The verb of an operation whose words run together: the word it starts
   with, if it is a known one, else from its method (the profile is given
   the methods of its path, not the operation's own). *)
let verbs =
  [
    ("list", "list");
    ("get", "retrieve");
    ("retrieve", "retrieve");
    ("create", "create");
    ("add", "create");
    ("update", "update");
    ("validate", "validate");
    ("delete", "delete");
  ]

let verb_of id ~methods =
  let l = String.lowercase_ascii id in
  match List.find_opt (fun (v, _) -> String.starts_with ~prefix:v l) verbs with
  | Some (_, v) -> v
  | None -> (
      match methods with
      | [ "post" ] -> "update"
      | [ "delete" ] -> "delete"
      | _ -> "retrieve")

(* A name from the verb and the path: the path's resources, singular
   before a parameter, with the organization's scope and the group's name
   left out and a project's kept. *)
let name_from_path ~group ~verb path =
  let path =
    match String.index_opt path '?' with
    | Some i -> String.sub path 0 i
    | None -> path
  in
  let segs = List.filter (( <> ) "") (String.split_on_char '/' path) in
  let segs = match segs with "organization" :: rest -> rest | l -> l in
  (* An action's own segment, such as /validate, is the verb. *)
  let segs =
    match List.rev segs with
    | a :: rest when a = verb -> List.rev rest
    | _ -> segs
  in
  let group_words =
    String.split_on_char '_'
      (String.lowercase_ascii
         (String.map (fun c -> if c = ' ' then '_' else c) group))
  in
  let rec resources = function
    | [] -> []
    | s :: p :: rest when is_param p -> singular s :: resources rest
    | p :: rest when is_param p -> resources rest
    | s :: rest -> s :: resources rest
  in
  let res = resources segs in
  let res =
    match res with
    | g :: rest when List.mem g group_words && rest <> [] -> rest
    | l -> l
  in
  let res =
    if verb = "create" then
      List.rev
        (match List.rev res with r :: rs -> singular r :: rs | [] -> [])
    else res
  in
  String.concat "_" (verb :: res)

(* Names that the rules above would not give. *)
let renamed =
  [
    ("Getinputtokencounts", "count_input_tokens");
    ("Compactconversation", "compact");
    ("OrganizationDecisionsusage", "list_usage_decisions");
  ]

let method_name ~group ~path ~methods o =
  match str "operationId" o with
  | None -> Profile.operation_name ~group ~path ~methods o
  | Some id -> (
      let beta, base =
        if String.starts_with ~prefix:"beta_" id then
          (true, String.sub id 5 (String.length id - 5))
        else (false, id)
      in
      (* ChatKit's ids end in Method (CreateChatSessionMethod). *)
      let base =
        if String.ends_with ~suffix:"Method" base && String.length base > 6 then
          String.sub base 0 (String.length base - 6)
        else base
      in
      let o =
        match o with
        | `Assoc kv ->
            `Assoc
              (List.map
                 (fun (k, v) ->
                   if k = "operationId" then (k, `String base) else (k, v))
                 kv)
        | o -> o
      in
      let with_beta n = if beta then "beta_" ^ n else n in
      match List.assoc_opt base renamed with
      | Some n -> Some (with_beta n)
      | None when run_together base ->
          Some
            (with_beta
               (name_from_path ~group ~verb:(verb_of base ~methods) path))
      | None ->
          Option.map with_beta (Profile.operation_name ~group ~path ~methods o))

(* Lists: {data, first_id, last_id, has_more} from ?after, the last
   item's id; else {data, has_more} from ?after; or {data, has_more,
   next_page} and {data, has_more, next}, from ?page or ?after. *)
let page ?(in_last_item = false) ~next ~param () =
  {
    Profile.items = "data";
    next;
    more = Some "has_more";
    param;
    backward = None;
    in_last_item;
    next_url = false;
    any_items = false;
    next_in = [];
  }

let profile =
  {
    Profile.default with
    api = "the OpenAI API";
    spec = "OpenAI's OpenAPI specification";
    generator = "openai-gen";
    method_name;
    env = Some "OPENAI";
    credentials = Some [ ("OPENAI_API_KEY", Bearer) ];
    pages =
      [
        page ~next:"last_id" ~param:"after" ();
        page ~next:"next_page" ~param:"page" ();
        page ~next:"next" ~param:"after" ();
        page ~next:"next" ~param:"page" ();
        page ~in_last_item:true ~next:"id" ~param:"after" ();
      ];
    (* The events of streamed responses (stream: true), which the
       specification gives as text/event-stream, and those of Realtime and
       Live sessions, which no operation refers to. *)
    extra_schemas =
      (function
      | "Chat" -> [ "CreateChatCompletionStreamResponse" ]
      | "Responses" ->
          [
            "ResponseStreamEvent";
            "BetaResponseStreamEvent";
            (* Over WebSocket: the client's events, and the server's
               besides the stream's. *)
            "ResponsesClientEvent";
            "ResponseWsError";
            "ResponseSteerAcceptedEvent";
            "ResponseSteerPendingEvent";
            "ResponseSteerFailedEvent";
          ]
      | "Audio" ->
          [
            "CreateSpeechResponseStreamEvent";
            "CreateTranscriptionResponseStreamEvent";
          ]
      | "Images" -> [ "ImageGenStreamEvent"; "ImageEditStreamEvent" ]
      | "Agents" -> [ "SessionEvent" ]
      (* The events of a Realtime session, over WebSocket. *)
      | "Realtime" -> [ "RealtimeClientEvent"; "RealtimeServerEvent" ]
      (* Those of a Live session's three WebSockets: the primary one, a
         sideband attached to it, and a fork of a stored session, whose
         server events are the primary one's. *)
      | "Live" ->
          [
            "LiveClientEvent";
            "LiveServerEvent";
            "LiveSidebandClientEvent";
            "LiveSidebandServerEvent";
            "LiveForkClientEvent";
          ]
      | _ -> []);
    (* The betas that some groups require: the Agents API answers 400
       without its header, which the specification shows only in
       examples, as it does ChatKit's. *)
    operation_headers =
      (fun (o : Profile.operation) ->
        if String.starts_with ~prefix:"/agents" o.path then
          [ ("OpenAI-Beta", "agents=v1") ]
        else if String.starts_with ~prefix:"/chatkit" o.path then
          [ ("OpenAI-Beta", "chatkit_beta=v1") ]
        else []);
    (* As OpenAI's own SDKs: 408, 409, 429 and 5xx retried, whatever the
       method, unless x-should-retry says otherwise. *)
    retry_rules =
      Some
        "{ Retry.default_rules with classify = Retry.should_retry_header \
         \"x-should-retry\" (Retry.classify ~conflict:true); retry_all_methods \
         = true }";
    (* A response that is not streamed may take minutes: OpenAI's own SDKs
       wait 10. *)
    timeout = Some 600.;
  }

(* The operations left out: those of the Assistants API (assistants,
   threads, runs), which OpenAI shut down on 2026-08-26, for the Responses
   and Conversations APIs; the specification still has them. *)
let removed_tags = [ "Assistants" ]

let without_removed_operations = function
  | `Assoc kv ->
      let tagged o =
        match o with
        | `Assoc ov -> (
            match List.assoc_opt "tags" ov with
            | Some (`List tags) ->
                List.exists
                  (function `String t -> List.mem t removed_tags | _ -> false)
                  tags
            | _ -> false)
        | _ -> false
      in
      let path = function
        | `Assoc ops -> `Assoc (List.filter (fun (_, o) -> not (tagged o)) ops)
        | p -> p
      in
      let paths = function
        | `Assoc ps ->
            `Assoc
              (List.filter_map
                 (fun (k, p) ->
                   match path p with
                   | `Assoc ops
                     when List.for_all
                            (fun (m, _) -> m = "parameters" || m = "summary")
                            ops ->
                       None
                   | p -> Some (k, p))
                 ps)
        | ps -> ps
      in
      `Assoc
        (List.map
           (fun (k, v) -> if k = "paths" then (k, paths v) else (k, v))
           kv)
  | spec -> spec

let rec mkdir_p d =
  if not (Sys.file_exists d) then (
    mkdir_p (Filename.dirname d);
    Sys.mkdir d 0o755)

let () =
  match Sys.argv with
  | [| _; spec; outdir; webhooks_dir |] ->
      let spec =
        Library.prepare
          (without_removed_operations (Yojson.Safe.from_file spec))
      in
      (* The events of OpenAI's webhooks, from the specification's
         webhooks: their schemas in the bindings, and a variant of them in
         webhooks/. *)
      let events = Webhook_events.of_spec spec in
      let r =
        Library.generate ~public_name:"openai-api"
          ~extra:[ ("webhook_events", Webhook_events.schemas events) ]
          ~profile ~spec ~library:"openai_api" ()
      in
      mkdir_p webhooks_dir;
      let mli, ml =
        Webhook_events.files ~generator:"openai-gen" ~api:"OpenAI"
          ~check:"Openai_webhooks.receive" ~library:"Openai_api"
          ~module_of:r.schema_module events
      in
      List.iter
        (fun (f, s) ->
          Out_channel.with_open_bin (Filename.concat webhooks_dir f) (fun oc ->
              output_string oc s))
        [ ("event.mli", mli); ("event.ml", ml) ];
      mkdir_p outdir;
      List.iter
        (fun (f, s) ->
          Out_channel.with_open_bin (Filename.concat outdir f) (fun oc ->
              output_string oc s))
        r.files;
      List.iter
        (fun (f, (s : Normalise.skipped)) ->
          Printf.printf "  skipped %s.%s (%s %s): %s\n" f s.sk_fn s.sk_meth
            s.sk_path s.reason)
        r.skipped;
      Printf.printf
        "%d groups, %d operations (%d skipped), %d schemas in %d units\n"
        r.groups r.operations (List.length r.skipped) r.schemas r.units
  | _ ->
      prerr_endline "usage: openai-gen SPEC OUTDIR WEBHOOKS_DIR";
      exit 2
