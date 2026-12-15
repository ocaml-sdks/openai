(* live_check: a Live session (GPT-Live, in alpha) with Lwt, with the key
   in OPENAI_API_KEY and the model given as argument (gpt-live-1.1 by
   default): it starts the session, closes it at once, and prints the
   events, the session's usage, and how the connection ended. Billed for
   the session's few seconds. *)

module L = Openai_api.Live
module S = Openai_realtime_lwt

let ( let* ) = Lwt.bind
let model = if Array.length Sys.argv > 1 then Sys.argv.(1) else "gpt-live-1.1"

let start : Openai_live.Primary.client_event =
  Session_start
    (L.Live_session_start_event.make
       ~session:
         (L.Live_session_create_params.make ~model ~instructions:"Say nothing."
            ())
       ())

let close : Openai_live.Primary.client_event =
  Session_close (L.Live_session_close_param.make ())

let name : Openai_live.Primary.server_event -> string = function
  | Session_started _ -> "session.started"
  | Session_closed _ -> "session.closed"
  | Session_usage_updated _ -> "session.usage.updated"
  | Error _ -> "error"
  | Info _ -> "info"
  | Other _ -> "other"
  | _ -> "another known event"

let session s =
  let* () = S.send s start in
  let seen = Hashtbl.create 8 in
  let rec read () =
    Lwt.try_bind
      (fun () -> S.receive s)
      (function
        | None ->
            print_endline "the session ended";
            S.close s
        | Some e -> (
            let n = name e in
            if not (Hashtbl.mem seen n) then (
              Hashtbl.add seen n ();
              Printf.printf "event: %s\n%!" n);
            match e with
            | Session_started e ->
                Printf.printf "model: %s\n%!" e.session.model;
                let* () = S.send s close in
                read ()
            | Session_closed e ->
                Printf.printf "closed: %s, usage: %d seconds\n%!" e.reason
                  e.usage.seconds;
                read ()
            | Error e ->
                Printf.printf "error event: %s\n%!" e.error.message;
                let* () = S.close s in
                read ()
            | _ -> read ()))
      (function
        | Openapi_runner.Error (Unexpected { reason; _ }) ->
            Printf.printf "does not decode: %s\n%!" reason;
            read ()
        | Openapi_runner.Error e ->
            Format.printf "receive: error: %a@." Openapi_runner.pp_error e;
            Lwt.return ()
        | e -> Lwt.fail e)
  in
  Lwt.pick
    [
      read ();
      (let* () = Lwt_unix.sleep 60. in
       print_endline "no session.closed within 60 s";
       Lwt.return ());
    ]

let () =
  Lwt_main.run
    (Lwt.try_bind
       (fun () -> S.Live.connect (Openai_lwt.Client.from_env ()))
       session
       (function
         | Openapi_runner.Error e ->
             Format.printf "connect: error: %a@." Openapi_runner.pp_error e;
             Lwt.return ()
         | e -> Lwt.fail e))
