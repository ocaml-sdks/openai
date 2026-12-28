(* realtime_check: a Realtime session over WebSocket, with Eio and the key
   in OPENAI_API_KEY: a text answer of at most 50 tokens, from the model
   given as the first argument, gpt-realtime-mini by default. Billed: a
   few hundred tokens. It prints the events as they come, by type, then
   the answer and its usage. An event that does not decode is printed
   with its type, and the session goes on; after a minute, it stops. *)

open Realtime_common

let () =
  Eio_main.run @@ fun env ->
  let net = Eio.Stdenv.net env in
  Eio.Switch.run @@ fun sw ->
  let client =
    Openai_eio.Client.from_env
      (Openapi_eio.make ~sw ~net ~clock:(Eio.Stdenv.clock env) ())
  in
  match
    Openai_websocket_eio.connect ~sw ~net ~clock:(Eio.Stdenv.clock env) client
      ~model
  with
  | exception Openapi_runner.Error e ->
      Format.printf "connect: error: %a@." Openapi_runner.pp_error e
  | session -> (
      Openai_websocket_eio.send session hello;
      let text = Buffer.create 64 in
      let seen = Hashtbl.create 8 in
      let rec read () =
        match Openai_websocket_eio.receive session with
        | exception Openapi_runner.Error (Unexpected { body; _ }) ->
            Printf.printf "does not decode: an event of type %s\n%!"
              (event_type body);
            read ()
        | exception Openapi_runner.Error e ->
            Format.printf "receive: error: %a@." Openapi_runner.pp_error e
        | None -> print_endline "closed by the server"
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
                Openai_websocket_eio.close session;
                read ()
            | Error e ->
                Printf.printf "error event: %s\n" e.error.message;
                Openai_websocket_eio.close session;
                read ()
            | _ -> read ())
      in
      try Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 60. read
      with Eio.Time.Timeout -> print_endline "no response.done within 60 s")
