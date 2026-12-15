(* A Realtime session with the JavaScript transport, under node, against a
   fake WebSocket that this test installs in place of the environment's
   and through which it plays the server: no network. The fake records
   the URL, the subprotocols and what the client sends; the test gives
   the client its messages and its close. *)

open Js_of_ocaml
module R = Openapi_runner
module E = Openai_api.Realtime
module S = Openai_websocket_js

let ( let* ) = Lwt.bind

(* The fake: it opens, or fails, after a turn of the event loop, as a
   WebSocket does, and answers [close] with a close event. The last one
   made is [__ws]. *)
let () =
  Js.Unsafe.set Js.Unsafe.global "__fail" Js._false;
  Js.Unsafe.set Js.Unsafe.global "WebSocket"
    (Js.Unsafe.js_expr
       {|(class {
           constructor(url, protocols) {
             this.url = url; this.protocols = protocols; this.readyState = 0;
             this.sent = []; globalThis.__ws = this;
             setTimeout(() => {
               if (globalThis.__fail) {
                 this.readyState = 3;
                 this.onerror && this.onerror({});
                 this.onclose && this.onclose({code: 1006, reason: ""});
               } else {
                 this.readyState = 1;
                 this.onopen && this.onopen({});
               }
             }, 0);
           }
           send(s) { this.sent.push(s); }
           close(code) {
             this.readyState = 2;
             setTimeout(() => {
               this.readyState = 3;
               this.onclose && this.onclose({code: code, reason: ""});
             }, 0);
           }
         })|})

let ws () = Js.Unsafe.get Js.Unsafe.global "__ws"

(* The server's side. *)
let server_text s =
  Js.Unsafe.meth_call (ws ()) "onmessage"
    [|
      Js.Unsafe.inject
        (Js.Unsafe.obj [| ("data", Js.Unsafe.inject (Js.string s)) |]);
    |]
  |> ignore

let server_binary s =
  let buffer : Js.Unsafe.any =
    Js.Unsafe.fun_call
      (Js.Unsafe.js_expr "(s) => new TextEncoder().encode(s).buffer")
      [| Js.Unsafe.inject (Js.string s) |]
  in
  Js.Unsafe.meth_call (ws ()) "onmessage"
    [|
      Js.Unsafe.inject (Js.Unsafe.obj [| ("data", Js.Unsafe.inject buffer) |]);
    |]
  |> ignore

let server_close code =
  Js.Unsafe.set (ws ()) "readyState" 3;
  Js.Unsafe.meth_call (ws ()) "onclose"
    [| Js.Unsafe.inject (Js.Unsafe.obj [| ("code", Js.Unsafe.inject code) |]) |]
  |> ignore

let show_request () =
  let w = ws () in
  let protocols : Js.js_string Js.t Js.js_array Js.t =
    Js.Unsafe.get w "protocols"
  in
  Printf.printf "  server: %s, subprotocols %s\n"
    (Js.to_string (Js.Unsafe.get w "url"))
    (String.concat ", "
       (Array.to_list (Array.map Js.to_string (Js.to_array protocols))))

let show_sent () =
  let sent : Js.js_string Js.t Js.js_array Js.t =
    Js.Unsafe.get (ws ()) "sent"
  in
  Array.iter
    (fun s -> Printf.printf "  server: text %s\n" (Js.to_string s))
    (Js.to_array sent);
  Js.Unsafe.set (ws ()) "sent" (Js.array [||])

let delta i d =
  Printf.sprintf
    {|{"type":"response.output_text.delta","event_id":"e%d","response_id":"r","item_id":"i","output_index":0,"content_index":0,"delta":%S}|}
    i d

let show_event : Openai_realtime.server_event -> string = function
  | Response_output_text_delta d -> Printf.sprintf "text delta %S" d.delta
  | Error e -> Printf.sprintf "error event: %s" e.error.message
  | Other j ->
      Printf.sprintf "other: %s"
        (Result.get_ok (Jsont_bytesrw.encode_string Jsont.json j))
  | _ -> "another event"

let create () = E.Realtime_client_event_response_create.make ()

let outcome name f =
  let* r =
    Lwt.catch
      (fun () ->
        let* v = f () in
        Lwt.return (match v with `Ok -> "ok" | `None -> "None"))
      (function
        | R.Error (Transport m) -> Lwt.return ("transport error: " ^ m)
        | R.Error e -> Lwt.return (Format.asprintf "%a" R.pp_error e)
        | e -> Lwt.fail e)
  in
  Printf.printf "  client: %s: %s\n" name r;
  Lwt.return ()

let send s () =
  let* () = S.send s (Response_create (create ())) in
  Lwt.return `Ok

let receive s () =
  let* e = S.receive s in
  Lwt.return (match e with Some _ -> `Ok | None -> `None)

let client auth = Openai_lwt.Client.make auth

let session () =
  print_endline "== a session";
  let* s = S.connect (client (R.Token "sk-test")) ~model:"gpt-realtime" in
  show_request ();
  let* () = S.send s (Response_create (create ())) in
  show_sent ();
  server_text (delta 1 "Hel");
  (* A binary message holds text too. *)
  server_binary (delta 2 "lo");
  server_text {|{"type":"future.event","x":1}|};
  server_text
    {|{"type":"error","event_id":"e3","error":{"type":"invalid_request_error","message":"Unknown parameter"}}|};
  server_text "not an event";
  server_close 1000;
  let rec loop () =
    Lwt.catch
      (fun () ->
        let* e = S.receive s in
        match e with
        | Some e ->
            Printf.printf "  client: %s\n" (show_event e);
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
  let* () = outcome "receive" (receive s) in
  outcome "send" (send s)

(* The client closes the session, the server answers. *)
let closing () =
  print_endline "== the client closes";
  let* s =
    S.connect
      (client (R.Headers [ ("Authorization", "Bearer ek_ephemeral") ]))
      ~model:"gpt-realtime"
  in
  show_request ();
  let* () = S.close s in
  let* () = outcome "receive" (receive s) in
  outcome "send" (send s)

(* The connection ends without a close frame. *)
let broken () =
  print_endline "== a broken connection";
  let* s = S.connect (client (R.Headers [])) ~model:"x" in
  show_request ();
  server_close 1006;
  let* () = outcome "send" (send s) in
  let* () = outcome "receive" (receive s) in
  let* () = outcome "close" (fun () -> Lwt.map (fun () -> `Ok) (S.close s)) in
  outcome "receive" (receive s)

let failed () =
  print_endline "== a connection that fails";
  Js.Unsafe.set Js.Unsafe.global "__fail" Js._true;
  let* () =
    outcome "connect" (fun () ->
        Lwt.map (fun _ -> `Ok) (S.connect (client (R.Token "k")) ~model:"x"))
  in
  Js.Unsafe.set Js.Unsafe.global "__fail" Js._false;
  print_endline "== no WebSocket";
  Js.Unsafe.delete Js.Unsafe.global "WebSocket";
  outcome "connect" (fun () ->
      Lwt.map (fun _ -> `Ok) (S.connect (client (R.Token "k")) ~model:"x"))

let () =
  Lwt.async (fun () ->
      Lwt.catch
        (fun () ->
          let* () = session () in
          let* () = closing () in
          let* () = broken () in
          let* () = failed () in
          (* Node exits when nothing is left to do, without flushing. *)
          flush stdout;
          Lwt.return ())
        (fun e ->
          Printf.printf "FAILED: %s\n" (Printexc.to_string e);
          exit 1))
