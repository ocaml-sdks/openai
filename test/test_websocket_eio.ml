(* Realtime, Live and Responses sessions with Eio, against the scripted
   server of Ws_fixture on a local port. The same scripts as
   test_websocket_lwt's, with the same output. Each case prints the
   client's lines, then the server's. *)

module R = Openapi_runner
module S = Openai_websocket_eio
module F = Ws_fixture

type env = {
  sw : Eio.Switch.t;
  net : Eio_unix.Net.t;
  clock : float Eio.Time.clock_ty Eio.Resource.t;
}

let client env ?(auth = R.Headers []) port =
  Openai_eio.Client.make ~base_url:(F.base_url port) auth
    (Openapi_eio.make ~sw:env.sw ~net:env.net ~clock:env.clock ())

let key = R.Token "sk-test"

(* Runs [f] with the port of a server that runs [script], in a switch of
   its own. *)
let case env name script f =
  Printf.printf "== %s\n%!" name;
  let port, finish = F.start script in
  Eio.Switch.run (fun sw -> f { env with sw } port);
  (* Not in Eio's thread, which closes connections. *)
  List.iter print_endline (Eio_unix.run_in_systhread finish);
  flush stdout

let connect env ?auth port ~model =
  S.connect ~sw:env.sw ~net:env.net ~clock:env.clock (client env ?auth port)
    ~model

let show_error f =
  try f ()
  with R.Error e -> Format.printf "  client: error: %a@." R.pp_error e

let session env =
  case env "a session" F.session @@ fun env port ->
  let s = connect env ~auth:key port ~model:"gpt-realtime" in
  S.send s (Response_create (F.response_create_event ()));
  let rec loop () =
    match S.receive s with
    | Some e ->
        Printf.printf "  client: %s\n" (F.show_event e);
        loop ()
    | None -> print_endline "  client: closed"
    | exception R.Error (Unexpected { body; _ }) ->
        (* Not the reason: it holds jsont's message. *)
        Printf.printf "  client: unexpected: %s\n" body;
        loop ()
  in
  loop ();
  Printf.printf "  client: close code %s\n" (F.show_close_code (S.close_code s));
  Printf.printf "  client: and again: %b\n" (S.receive s = None);
  show_error (fun () -> S.send s (Response_create (F.response_create_event ())))

let refused env name script =
  case env name script @@ fun env port ->
  show_error (fun () -> ignore (connect env port ~model:"x"))

(* The client closes the session, with no [receive] waiting: [close]
   reads the server's answer, and releases the connection. *)
let closing env =
  case env "the client closes" F.closing @@ fun env port ->
  let s = connect env port ~model:"x" in
  S.close s;
  Printf.printf "  client: then receive: %s\n"
    (match S.receive s with None -> "None" | Some e -> F.show_event e)

(* The server goes away after the handshake: each call fails with a
   [Transport] error, or gives [None] once the session is closed. *)
let broken env =
  case env "a broken connection" F.broken @@ fun env port ->
  let s = connect env port ~model:"x" in
  let outcome name f =
    let r =
      match f () with
      | `Ok -> "ok"
      | `None -> "None"
      | exception R.Error (Transport _) -> "transport error"
      | exception R.Error e -> Format.asprintf "%a" R.pp_error e
    in
    Printf.printf "  client: %s: %s\n" name r
  in
  let send () =
    S.send s (Response_create (F.response_create_event ()));
    `Ok
  in
  let receive () = match S.receive s with Some _ -> `Ok | None -> `None in
  outcome "receive" receive;
  outcome "send" send;
  outcome "send" send;
  outcome "close" (fun () ->
      S.close s;
      `Ok);
  outcome "receive" receive

let live env =
  case env "a Live session" F.live @@ fun env port ->
  let s =
    S.Live.connect ~sw:env.sw ~net:env.net ~clock:env.clock
      (client env ~auth:key port)
  in
  S.send s F.session_start;
  let rec loop () =
    match S.receive s with
    | Some e ->
        Printf.printf "  client: %s\n" (F.show_live e);
        (match e with
        | Session_output_transcript_delta _ -> S.send s F.session_close
        | _ -> ());
        loop ()
    | None ->
        Printf.printf "  client: closed, close code %s\n"
          (F.show_close_code (S.close_code s))
  in
  show_error loop;
  show_error (fun () ->
      S.close s;
      print_endline "  client: close: ok")

let live_refused env =
  case env "a Live session with a wrong key" F.live_refused @@ fun env port ->
  show_error (fun () ->
      ignore
        (S.Live.connect ~sw:env.sw ~net:env.net ~clock:env.clock
           (client env port)))

(* Two turns' events on one connection, then the client closes it, after
   the error event. *)
let responses env =
  case env "responses over WebSocket" F.responses @@ fun env port ->
  let s =
    S.Responses.connect ~sw:env.sw ~net:env.net ~clock:env.clock
      (client env port)
  in
  S.send s F.response_create;
  let rec loop () =
    match S.receive s with
    | Some e ->
        Printf.printf "  client: %s\n" (F.show_responses e);
        (match e.event with Error _ -> S.close s | _ -> ());
        loop ()
    | None ->
        Printf.printf "  client: closed, close code %s\n"
          (F.show_close_code (S.close_code s))
  in
  show_error loop

(* Plain ws:// to another host, which the client does not allow. *)
let cleartext env =
  print_endline "== plain ws to another host";
  show_error (fun () ->
      ignore
        (S.connect ~sw:env.sw ~net:env.net ~clock:env.clock
           (Openai_eio.Client.make ~base_url:"http://api.example.com/v1"
              (R.Headers [])
              (Openapi_eio.make ~sw:env.sw ~net:env.net ~clock:env.clock ()))
           ~model:"x"))

let () =
  Eio_main.run @@ fun stdenv ->
  Eio.Switch.run @@ fun sw ->
  let env =
    { sw; net = Eio.Stdenv.net stdenv; clock = Eio.Stdenv.clock stdenv }
  in
  session env;
  refused env "a wrong key" F.wrong_key;
  refused env "a wrong Sec-WebSocket-Accept" F.wrong_accept;
  closing env;
  broken env;
  live env;
  live_refused env;
  responses env;
  cleartext env
