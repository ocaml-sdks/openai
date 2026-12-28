(* Realtime, Live and Responses sessions with Lwt, against the scripted
   server of Ws_fixture on a local port. The same scripts as
   test_websocket_eio's, with the same output. Each case prints the
   client's lines, then the server's. *)

module R = Openapi_runner
module S = Openai_websocket_lwt
module F = Ws_fixture

let ( let* ) = Lwt.bind

let client ?(auth = R.Headers []) port =
  Openai_lwt.Client.make ~base_url:(F.base_url port) auth

let key = R.Token "sk-test"

(* Runs [f] with the port of a server that runs [script]. *)
let case name script f =
  Printf.printf "== %s\n%!" name;
  let port, finish = F.start script in
  let* () = f port in
  (* Not in Lwt's thread, which closes connections. *)
  let* log = Lwt_preemptive.detach finish () in
  List.iter print_endline log;
  Lwt.return ()

let show_error f =
  Lwt.catch f (function
    | R.Error e ->
        Format.printf "  client: error: %a@." R.pp_error e;
        Lwt.return ()
    | e -> Lwt.fail e)

let session () =
  case "a session" F.session @@ fun port ->
  let* s = S.connect (client ~auth:key port) ~model:"gpt-realtime" in
  let* () = S.send s (Response_create (F.response_create_event ())) in
  let rec loop () =
    Lwt.catch
      (fun () ->
        let* e = S.receive s in
        match e with
        | Some e ->
            Printf.printf "  client: %s\n" (F.show_event e);
            loop ()
        | None ->
            print_endline "  client: closed";
            Lwt.return ())
      (function
        | R.Error (Unexpected { body; _ }) ->
            (* Not the reason: it holds jsont's message. *)
            Printf.printf "  client: unexpected: %s\n" body;
            loop ()
        | e -> Lwt.fail e)
  in
  let* () = loop () in
  Printf.printf "  client: close code %s\n" (F.show_close_code (S.close_code s));
  let* e = S.receive s in
  Printf.printf "  client: and again: %b\n" (e = None);
  show_error (fun () -> S.send s (Response_create (F.response_create_event ())))

let refused name script =
  case name script @@ fun port ->
  show_error (fun () ->
      let* _ = S.connect (client port) ~model:"x" in
      Lwt.return ())

(* The client closes the session, with no [receive] waiting: [close]
   reads the server's answer, and releases the connection. *)
let closing () =
  case "the client closes" F.closing @@ fun port ->
  let* s = S.connect (client port) ~model:"x" in
  let* () = S.close s in
  let* e = S.receive s in
  Printf.printf "  client: then receive: %s\n"
    (match e with None -> "None" | Some e -> F.show_event e);
  Lwt.return ()

(* The server goes away after the handshake: each call fails with a
   [Transport] error, or gives [None] once the session is closed. *)
let broken () =
  case "a broken connection" F.broken @@ fun port ->
  let* s = S.connect (client port) ~model:"x" in
  let outcome name f =
    let* r =
      Lwt.catch
        (fun () ->
          let* v = f () in
          Lwt.return (match v with `Ok -> "ok" | `None -> "None"))
        (function
          | R.Error (Transport _) -> Lwt.return "transport error"
          | R.Error e -> Lwt.return (Format.asprintf "%a" R.pp_error e)
          | e -> Lwt.fail e)
    in
    Printf.printf "  client: %s: %s\n" name r;
    Lwt.return ()
  in
  let send () =
    let* () = S.send s (Response_create (F.response_create_event ())) in
    Lwt.return `Ok
  in
  let receive () =
    let* e = S.receive s in
    Lwt.return (match e with Some _ -> `Ok | None -> `None)
  in
  let* () = outcome "receive" receive in
  let* () = outcome "send" send in
  let* () = outcome "send" send in
  let* () =
    outcome "close" (fun () ->
        let* () = S.close s in
        Lwt.return `Ok)
  in
  outcome "receive" receive

let live () =
  case "a Live session" F.live @@ fun port ->
  let* s = S.Live.connect (client ~auth:key port) in
  let* () = S.send s F.session_start in
  let rec loop () =
    let* e = S.receive s in
    match e with
    | Some e ->
        Printf.printf "  client: %s\n" (F.show_live e);
        let* () =
          match e with
          | Session_output_transcript_delta _ -> S.send s F.session_close
          | _ -> Lwt.return ()
        in
        loop ()
    | None ->
        Printf.printf "  client: closed, close code %s\n"
          (F.show_close_code (S.close_code s));
        Lwt.return ()
  in
  let* () = show_error loop in
  show_error (fun () ->
      let* () = S.close s in
      print_endline "  client: close: ok";
      Lwt.return ())

let live_refused () =
  case "a Live session with a wrong key" F.live_refused @@ fun port ->
  show_error (fun () ->
      let* _ = S.Live.connect (client port) in
      Lwt.return ())

(* Two turns' events on one connection, then the client closes it, after
   the error event. *)
let responses () =
  case "responses over WebSocket" F.responses @@ fun port ->
  let* s = S.Responses.connect (client port) in
  let* () = S.send s F.response_create in
  let rec loop () =
    let* e = S.receive s in
    match e with
    | Some e ->
        Printf.printf "  client: %s\n" (F.show_responses e);
        let* () =
          match e.event with Error _ -> S.close s | _ -> Lwt.return ()
        in
        loop ()
    | None ->
        Printf.printf "  client: closed, close code %s\n"
          (F.show_close_code (S.close_code s));
        Lwt.return ()
  in
  show_error loop

(* Plain ws:// to another host, which the client does not allow. *)
let cleartext () =
  print_endline "== plain ws to another host";
  show_error (fun () ->
      let* _ =
        S.connect
          (Openai_lwt.Client.make ~base_url:"http://api.example.com/v1"
             (R.Headers []))
          ~model:"x"
      in
      Lwt.return ())

let () =
  Lwt_main.run
    (let* () = session () in
     let* () = refused "a wrong key" F.wrong_key in
     let* () = refused "a wrong Sec-WebSocket-Accept" F.wrong_accept in
     let* () = closing () in
     let* () = broken () in
     let* () = live () in
     let* () = live_refused () in
     let* () = responses () in
     cleartext ())
