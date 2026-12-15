(* live_check [MODEL] [--sideband] [--fork]: a Live session (GPT-Live, in
   alpha) with Lwt, with the key in OPENAI_API_KEY and the model MODEL
   (gpt-live-1.1 by default). It starts the session and closes it at
   once, and prints the events, the session's usage, and how each
   connection ended: with the server's close code, or without one.

   --sideband attaches a sideband to the session before it closes,
   prints the events that it replays for 3 seconds, and closes it.
   --fork starts the session with store set, so that OpenAI keeps it,
   then forks it once it ended, and closes the fork at once.

   Billed for the sessions' few seconds. *)

module L = Openai_api.Live
module S = Openai_websocket_lwt

let ( let* ) = Lwt.bind

let flags, args =
  List.partition
    (String.starts_with ~prefix:"--")
    (List.tl (Array.to_list Sys.argv))

let model = match args with m :: _ -> m | [] -> "gpt-live-1.1"
let sideband = List.mem "--sideband" flags
let fork = List.mem "--fork" flags

let ended name s =
  Printf.printf "%s: ended, %s\n%!" name
    (match S.close_code s with
    | Some c -> Printf.sprintf "close code %d" c
    | None -> "without a close frame")

let name : Openai_live.Primary.server_event -> string = function
  | Session_started _ -> "session.started"
  | Session_closed _ -> "session.closed"
  | Session_usage_updated _ -> "session.usage.updated"
  | Session_updated _ -> "session.updated"
  | Error _ -> "error"
  | Info _ -> "info"
  | Other _ -> "other"
  | _ -> "another known event"

(* Reads until the end of the session, printing each kind of event once,
   and the reason and usage of session.closed; [on_started] runs on
   session.started. *)
let read label s ~on_started =
  let seen = Hashtbl.create 8 in
  let rec go () =
    Lwt.try_bind
      (fun () -> S.receive s)
      (function
        | None ->
            ended label s;
            S.close s
        | Some e -> (
            let n = name e in
            if not (Hashtbl.mem seen n) then (
              Hashtbl.add seen n ();
              Printf.printf "%s: event %s\n%!" label n);
            match e with
            | Session_started e ->
                Printf.printf "%s: session %s, model %s\n%!" label e.session.id
                  e.session.model;
                let* () = on_started e.session.id in
                go ()
            | Session_closed e ->
                Printf.printf "%s: closed, %s, usage %d seconds\n%!" label
                  e.reason e.usage.seconds;
                go ()
            | Error e ->
                Printf.printf "%s: error event: %s\n%!" label e.error.message;
                let* () = S.close s in
                go ()
            | _ -> go ()))
      (function
        | Openapi_runner.Error (Unexpected { reason; _ }) ->
            Printf.printf "%s: does not decode: %s\n%!" label reason;
            go ()
        | Openapi_runner.Error e ->
            Format.printf "%s: receive: error: %a@." label
              Openapi_runner.pp_error e;
            Lwt.return ()
        | e -> Lwt.fail e)
  in
  go ()

(* The sideband's events for 3 seconds, then its close: the [receive]
   that waits reads the server's answer, and ends the reader. A timeout
   that cancelled that [receive] would close the connection instead. *)
let watch client session_id =
  let* sb = S.Live.attach client ~session_id in
  let seen = Hashtbl.create 8 in
  let rec go () =
    let* e = S.receive sb in
    match e with
    | None -> Lwt.return ()
    | Some e ->
        let n =
          match (e : Openai_live.Sideband.server_event) with
          | Session_started _ -> "session.started"
          | Session_closed _ -> "session.closed"
          | Other _ -> "other"
          | _ -> "another known event"
        in
        if not (Hashtbl.mem seen n) then (
          Hashtbl.add seen n ();
          Printf.printf "sideband: event %s\n%!" n);
        go ()
  in
  let reader = go () in
  let* () = Lwt_unix.sleep 3. in
  let* () = S.close sb in
  let* () = reader in
  ended "sideband" sb;
  Lwt.return ()

let start : Openai_live.Primary.client_event =
  Session_start
    (L.Live_session_start_event.make
       ~session:
         (L.Live_session_create_params.make ~model ~instructions:"Say nothing."
            ~store:fork ())
       ())

let close = L.Live_session_close_param.make ()

let main client =
  let* s = S.Live.connect client in
  let* () = S.send s start in
  let id = ref None in
  let* () =
    read "session" s ~on_started:(fun session_id ->
        id := Some session_id;
        let* () = if sideband then watch client session_id else Lwt.return () in
        S.send s (Session_close close))
  in
  match (fork, !id) with
  | true, Some session_id ->
      let* f = S.Live.fork client ~session_id in
      let* () =
        S.send f
          (Session_start
             (L.Live_fork_session_start_event.make
                ~session:(L.Live_fork_session_config_param.make ())
                ()))
      in
      read "fork" f ~on_started:(fun _ -> S.send f (Session_close close))
  | _ -> Lwt.return ()

let () =
  Lwt_main.run
    (Lwt.pick
       [
         Lwt.catch
           (fun () -> main (Openai_lwt.Client.from_env ()))
           (function
             | Openapi_runner.Error e ->
                 Format.printf "error: %a@." Openapi_runner.pp_error e;
                 Lwt.return ()
             | e -> Lwt.fail e);
         (let* () = Lwt_unix.sleep 90. in
          print_endline "not done within 90 s";
          Lwt.return ());
       ])
