(* realtime_check: a Realtime session over WebSocket, with Eio and the key
   in OPENAI_API_KEY: a text answer of at most 50 tokens, from the model
   given as the first argument, gpt-realtime-mini by default. Billed: a
   few hundred tokens. It prints the events as they come, by type, then
   the answer and its usage. An event that does not decode is printed
   with its type, and the session goes on; after a minute, it stops. *)

module A = Openai_api
module E = A.Realtime

let model =
  if Array.length Sys.argv > 1 then Sys.argv.(1) else "gpt-realtime-mini"

let name : Openai_realtime.server_event -> string = function
  | Session_created _ -> "session.created"
  | Response_created _ -> "response.created"
  | Response_output_text_delta _ -> "response.output_text.delta"
  | Response_done _ -> "response.done"
  | Error _ -> "error"
  | Other _ -> "other"
  | _ -> "another known event"

(* The [type] of an event that does not decode. *)
let event_type body =
  let typ =
    Jsont.Object.map Fun.id
    |> Jsont.Object.mem "type" Jsont.string ~dec_absent:"(none)"
    |> Jsont.Object.skip_unknown |> Jsont.Object.finish
  in
  match Jsont_bytesrw.decode_string typ body with
  | Ok t -> t
  | Error _ -> "(not JSON)"

let () =
  Eio_main.run @@ fun env ->
  let net = Eio.Stdenv.net env in
  let client =
    Openai_eio.Client.from_env
      (Openapi_eio.make ~net ~clock:(Eio.Stdenv.clock env) ())
  in
  Eio.Switch.run @@ fun sw ->
  match Openai_realtime_eio.connect ~sw ~net client ~model with
  | exception Openapi_runner.Error e ->
      Format.printf "connect: error: %a@." Openapi_runner.pp_error e
  | session -> (
      Openai_realtime_eio.send session
        (Response_create
           (E.Realtime_client_event_response_create.make
              ~response:
                (E.Realtime_response_create_params.make
                   ~output_modalities:[ Text ] ~max_output_tokens:(Int 50)
                   ~instructions:"Say hello in five words." ())
              ()));
      let text = Buffer.create 64 in
      let seen = Hashtbl.create 8 in
      let rec read () =
        match Openai_realtime_eio.receive session with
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
                (match d.response.usage with
                | Some u ->
                    let i = Option.value ~default:(-1) in
                    Printf.printf "tokens: %d in, %d out\n" (i u.input_tokens)
                      (i u.output_tokens)
                | None -> print_endline "no usage");
                Openai_realtime_eio.close session;
                read ()
            | Error e ->
                Printf.printf "error event: %s\n" e.error.message;
                Openai_realtime_eio.close session;
                read ()
            | _ -> read ())
      in
      try Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 60. read
      with Eio.Time.Timeout -> print_endline "no response.done within 60 s")
