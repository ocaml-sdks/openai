(* realtime_check_lwt: realtime_check with Lwt, on Unix: the same session,
   with the key in OPENAI_API_KEY, and the same output. Billed: a few
   hundred tokens. *)

open Realtime_common

let ( let* ) = Lwt.bind

let session s =
  let* () = Openai_websocket_lwt.send s hello in
  let text = Buffer.create 64 in
  let seen = Hashtbl.create 8 in
  let rec read () =
    Lwt.try_bind
      (fun () -> Openai_websocket_lwt.receive s)
      (function
        | None ->
            print_endline "closed by the server";
            Lwt.return ()
        | Some e -> (
            let n = name e in
            if not (Hashtbl.mem seen n) then (
              Hashtbl.add seen n ();
              Printf.printf "event: %s\n%!" n);
            match e with
            | Response_output_text_delta d ->
                Buffer.add_string text d.delta;
                read ()
            | Response_done d ->
                Printf.printf "answer: %s\n" (Buffer.contents text);
                usage d;
                let* () = Openai_websocket_lwt.close s in
                read ()
            | Error e ->
                Printf.printf "error event: %s\n" e.error.message;
                let* () = Openai_websocket_lwt.close s in
                read ()
            | _ -> read ()))
      (function
        | Openapi_runner.Error (Unexpected { body; _ }) ->
            Printf.printf "does not decode: an event of type %s\n%!"
              (event_type body);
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
       print_endline "no response.done within 60 s";
       Lwt.return ());
    ]

let () =
  Lwt_main.run
    (let client = Openai_lwt.Client.from_env () in
     Lwt.try_bind
       (fun () -> Openai_websocket_lwt.connect client ~model)
       session
       (function
         | Openapi_runner.Error e ->
             Format.printf "connect: error: %a@." Openapi_runner.pp_error e;
             Lwt.return ()
         | e -> Lwt.fail e))
