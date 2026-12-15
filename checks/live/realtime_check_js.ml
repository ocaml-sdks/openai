(* realtime_check_js: realtime_check with the JavaScript transport: the
   same session, with the key sent as a subprotocol, and the same output.
   Under node 22 or later, the key is in OPENAI_API_KEY; in a browser,
   realtime_check_js.html asks for an ephemeral key, which
   realtime_secret.exe makes. Billed: a few hundred tokens. *)

open Js_of_ocaml
open Realtime_common

let ( let* ) = Lwt.bind

let session s =
  let* () = Openai_websocket_js.send s hello in
  let text = Buffer.create 64 in
  let seen = Hashtbl.create 8 in
  let rec read () =
    Lwt.try_bind
      (fun () -> Openai_websocket_js.receive s)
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
                let* () = Openai_websocket_js.close s in
                read ()
            | Error e ->
                Printf.printf "error event: %s\n" e.error.message;
                let* () = Openai_websocket_js.close s in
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
      (let* () = Js_of_ocaml_lwt.Lwt_js.sleep 60. in
       print_endline "no response.done within 60 s";
       Lwt.return ());
    ]

(* In a browser: the page realtime_check_js.html, which asks for an
   ephemeral key (realtime_secret) and shows the output. *)
let in_browser =
  Js.Optdef.test (Js.Unsafe.get Js.Unsafe.global "document" : _ Js.Optdef.t)

let browser_client () =
  let out =
    Js.Unsafe.meth_call
      (Js.Unsafe.get Js.Unsafe.global "document")
      "getElementById"
      [| Js.Unsafe.inject (Js.string "output") |]
  in
  Sys_js.set_channel_flusher stdout (fun s ->
      ignore
        (Js.Unsafe.meth_call out "append" [| Js.Unsafe.inject (Js.string s) |]
          : Js.Unsafe.any));
  let key : Js.js_string Js.t Js.opt =
    Js.Unsafe.fun_call
      (Js.Unsafe.get Js.Unsafe.global "prompt")
      [|
        Js.Unsafe.inject (Js.string "An ephemeral key (realtime_secret.exe):");
      |]
  in
  match Js.Opt.to_option key with
  | Some k when Js.to_string k <> "" ->
      Some (Openai_lwt.Client.make (Openapi_runner.Token (Js.to_string k)))
  | _ ->
      print_endline "no key";
      flush stdout;
      None

let () =
  Lwt.async (fun () ->
      match
        if in_browser then browser_client ()
        else Some (Openai_lwt.Client.from_env ())
      with
      | None -> Lwt.return ()
      | Some client ->
          let* () =
            Lwt.try_bind
              (fun () -> Openai_websocket_js.connect client ~model)
              session
              (function
                | Openapi_runner.Error e ->
                    Format.printf "connect: error: %a@." Openapi_runner.pp_error
                      e;
                    Lwt.return ()
                | e -> Lwt.fail e)
          in
          flush stdout;
          Lwt.return ())
