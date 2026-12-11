(* models_check: requests that are not billed, with the key in
   OPENAI_API_KEY: the models, and the first page of files and its
   following pages. *)

module A = Openai_api

let ( let* ) = Lwt.bind

let step name f =
  Lwt.catch
    (fun () -> Lwt.map (fun s -> Printf.printf "%-24s %s\n%!" name s) (f ()))
    (function
      | Openai_lwt.Error e ->
          Lwt.return
            (Format.printf "%-24s error: %a@." name Openapi_runner.pp_error e)
      | e -> Lwt.fail e)

let () =
  let client = Openai_lwt.Client.from_env () in
  Lwt_main.run
    (let* () =
       step "models" (fun () ->
           Lwt.map
             (fun (r : A.Models.List_models_response.t) ->
               Printf.sprintf "%d" (List.length r.data))
             (Openai_lwt.run client (A.Models.list ())))
     in
     let* () =
       step "files, 2 a page" (fun () ->
           Lwt.map
             (fun l -> Printf.sprintf "%d in all" (List.length l))
             (Openai_lwt.all client (A.Files.list ~limit:2 ())))
     in
     step "an unknown model" (fun () ->
         Lwt.map
           (fun (m : A.Models.Model.t) -> m.id)
           (Openai_lwt.run client (A.Models.retrieve ~model:"no-such-model" ()))))
