(* realtime_secret: an ephemeral key for a Realtime session with the
   model given as argument (gpt-realtime-mini by default), made with the
   key in OPENAI_API_KEY; it prints the key alone, for
   realtime_check_js in a browser (realtime_check_js.html). The key
   expires after 10 minutes. Not billed: the session that uses it is. *)

open Realtime_common

let () =
  let client = Openai_lwt.Client.from_env () in
  let body =
    E.Realtime_create_client_secret_request.make
      ~session:
        (E.Realtime_create_client_secret_request_session.make
           ~type_:
             (Realtime (E.Realtime_session_create_request_ga.make ~model ()))
           ())
      ()
  in
  match
    Lwt_main.run (Openai_lwt.run client (E.create_client_secret ~body ()))
  with
  | (r : E.Realtime_create_client_secret_response.t) -> print_endline r.value
  | exception Openai_lwt.Error e ->
      Format.eprintf "realtime_secret: %a@." Openapi_runner.pp_error e;
      exit 1
