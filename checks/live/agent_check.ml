(* agent_check: two short agent sessions, streamed, against the live
   API, with the key in OPENAI_API_KEY. Each has no environment (no
   hosted sandbox), its agent inline (no saved agent), one short
   question, and a spending limit of 5 cents. Billed: their tokens. The
   model is OPENAI_CHECK_AGENT_MODEL, or else the first of [models] below
   that the account lists. The sessions are deleted afterwards.

   The first goes through agent_session_stream. The second is read past
   the event that says the session stopped, for up to 20 seconds, to see
   whether the API closes the stream there. *)

module A = Openai_api

let ( let* ) = Lwt.bind

(* The Agents guide's models, the smaller first. *)
let models =
  [
    "gpt-6-luna";
    "gpt-6.1-terra";
    "gpt-6-sol";
    "gpt-6.1-sol";
    "gpt-6.2-sol";
    "gpt-6-astra";
  ]

let pick available =
  match Sys.getenv_opt "OPENAI_CHECK_AGENT_MODEL" with
  | Some m -> m
  | None -> (
      match List.find_opt (fun m -> List.mem m available) models with
      | Some m -> m
      | None -> List.hd models)

let report name f =
  Lwt.catch f (function
    | Openai_lwt.Error (Unexpected { body; _ } as e) ->
        (* The data that did not decode, to see what came. *)
        Lwt.return
          (Format.printf "%s: error: %a@.  data: %S@." name
             Openapi_runner.pp_error e
             (if String.length body > 300 then String.sub body 0 300 ^ "..."
              else body))
    | Openai_lwt.Error e ->
        Lwt.return
          (Format.printf "%s: error: %a@." name Openapi_runner.pp_error e)
    | e -> Lwt.fail e)

let session_op model =
  A.Agents.create_session
    ~body:
      (A.Agents.Create_agent_session_params.make
         ~environment:(A.Agents.Environment_param.make ~type_:None ())
         ~agent:
           (A.Agents.Session_agent_config_param.make ~model
              ~instructions:"Answer in one short sentence." ())
         ~input:(String "Say hello to OCaml.")
         ~spend_control:
           (A.Agents.Session_budget_control_params.make ~limit:5L ())
         ~stream:true ())
    ()

(* The kinds of a stream's events, in order, with their counts. *)
let kinds l =
  let kind (e : A.Agents.Session_event.t) =
    match e.type_ with
    | Other j -> (
        match j with
        | Jsont.Object (ms, _) -> (
            match
              List.find_map
                (fun ((n, _), v) ->
                  match v with
                  | Jsont.String (s, _) when n = "type" -> Some s
                  | _ -> None)
                ms
            with
            | Some t -> "other:" ^ t
            | None -> "other")
        | _ -> "other")
    | _ -> (
        match
          Jsont_bytesrw.encode_string A.Agents.Session_event.jsont e
          |> Result.to_option
          |> Fun.flip Option.bind (fun s ->
              match Openapi_runtime.decode_json Jsont.json s with
              | Ok (Jsont.Object (ms, _)) ->
                  List.find_map
                    (fun ((n, _), v) ->
                      match v with
                      | Jsont.String (s, _) when n = "type" -> Some s
                      | _ -> None)
                    ms
              | _ -> None)
        with
        | Some t -> t
        | None -> "?")
  in
  let rec go = function
    | [] -> []
    | k :: rest -> (
        match go rest with
        | (k', n) :: tl when k' = k -> (k, n + 1) :: tl
        | tl -> (k, 1) :: tl)
  in
  String.concat " "
    (List.map
       (fun (k, n) -> if n = 1 then k else Printf.sprintf "%s x%d" k n)
       (go (List.rev_map kind l)))

let text l =
  String.concat ""
    (List.rev
       (List.filter_map
          (fun (e : A.Agents.Session_event.t) ->
            match e.type_ with
            | Agent_session_turn_output_text_delta d -> Some d.delta
            | _ -> None)
          l))

let errors l =
  List.filter_map
    (fun (e : A.Agents.Session_event.t) ->
      match e.type_ with
      | Error e ->
          Some
            (Printf.sprintf "error event: %s, %s: %s" e.error.type_
               (Option.value e.error.code ~default:"no code")
               e.error.message)
      | _ -> None)
    l

let session_line (s : A.Agents.Session_resource.t) =
  Printf.sprintf "%s, %s cents spent of 5, %s"
    (A.Agents.Session_status_resource.to_string s.status)
    (match s.spend_control.consumed with
    | Some c -> string_of_int c
    | None -> "?")
    (match s.usage with
    | Some u -> Printf.sprintf "%Ld tokens" u.total_tokens
    | None -> "no usage")

let delete client id =
  Lwt.catch
    (fun () ->
      Lwt.map
        (fun _ -> "deleted")
        (Openai_lwt.run client (A.Agents.delete_session ~session_id:id ())))
    (function
      | Openai_lwt.Error e ->
          Lwt.return
            (Format.asprintf "not deleted (%a): delete %s by hand"
               Openapi_runner.pp_error e id)
      | e -> Lwt.fail e)

let first client model =
  let events = ref [] in
  let on_event e =
    events := e :: !events;
    Lwt.return_unit
  in
  let start = Unix.gettimeofday () in
  let* s =
    Openai_lwt.agent_session_stream ~on_event client (session_op model)
  in
  let took = Unix.gettimeofday () -. start in
  let* deleted = delete client s.id in
  Printf.printf
    "agent_session_stream (%s): %.1f s, events %s\n  %S\n  %s; %s\n%!" model
    took (kinds !events) (text !events) (session_line s) deleted;
  List.iter (Printf.printf "  %s\n%!") (errors !events);
  Lwt.return_unit

(* Read on past the session's end: the stream closes, or 20 seconds
   pass. *)
let second client model =
  let events = ref [] and stopped = ref None and session = ref None in
  let on_item e =
    events := e :: !events;
    (match (!stopped, Openai_stream.session_end e) with
    | None, Some s ->
        stopped := Some (Unix.gettimeofday ());
        session := Some s
    | _ -> ());
    Lwt.return_unit
  in
  let stream =
    Lwt.map
      (fun _ -> `Closed (Unix.gettimeofday ()))
      (Openai_lwt.stream_with ~on_item ~whole:Fun.id client
         Openai_stream.agent_session (session_op model))
  in
  let rec open_after () =
    match !stopped with
    | Some t when Unix.gettimeofday () -. t >= 20. -> Lwt.return `Open
    | _ -> Lwt.bind (Lwt_unix.sleep 0.5) open_after
  in
  let* outcome = Lwt.pick [ stream; open_after () ] in
  let* deleted =
    match !session with
    | Some s -> delete client s.id
    | None -> Lwt.return "no session to delete"
  in
  let after =
    match (outcome, !stopped) with
    | `Closed t, Some s ->
        Printf.sprintf
          "the API closed the stream %.1f s after the session stopped" (t -. s)
    | `Closed _, None -> "the stream closed before the session stopped"
    | `Open, _ -> "the stream was still open 20 s after the session stopped"
  in
  Printf.printf "read on (%s): %s\n  events %s\n  %s\n%!" model after
    (kinds !events) deleted;
  List.iter (Printf.printf "  %s\n%!") (errors !events);
  Lwt.return_unit

let () =
  let client = Openai_lwt.Client.from_env () in
  Lwt_main.run
    (let* available =
       Lwt.catch
         (fun () ->
           Lwt.map
             (fun (r : A.Models.List_models_response.t) ->
               List.map (fun (m : A.Models.Model.t) -> m.id) r.data)
             (Openai_lwt.run client (A.Models.list ())))
         (function Openai_lwt.Error _ -> Lwt.return [] | e -> Lwt.fail e)
     in
     let model = pick available in
     let* () = report "agent_session_stream" (fun () -> first client model) in
     report "read on" (fun () -> second client model))
