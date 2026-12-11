include Openapi_lwt.Make (Openai_api.Api)

let chat_stream ?timeout ?retry ?idempotent ?follow_redirects ?headers
    ?on_response ?on_retry ?credentials ?deadline ?on_chunk client op =
  stream_with ?timeout ?retry ?idempotent ?follow_redirects ?headers
    ?on_response ?on_retry ?credentials ?deadline ?on_item:on_chunk
    ~whole:Fun.id client Openai_stream.chat op

let responses_stream ?timeout ?retry ?idempotent ?follow_redirects ?headers
    ?on_response ?on_retry ?credentials ?deadline ?on_event client op =
  stream_with ?timeout ?retry ?idempotent ?follow_redirects ?headers
    ?on_response ?on_retry ?credentials ?deadline ?on_item:on_event
    ~whole:Fun.id client Openai_stream.responses op

let beta_responses_stream ?timeout ?retry ?idempotent ?follow_redirects ?headers
    ?on_response ?on_retry ?credentials ?deadline ?on_event client op =
  stream_with ?timeout ?retry ?idempotent ?follow_redirects ?headers
    ?on_response ?on_retry ?credentials ?deadline ?on_item:on_event
    ~whole:Fun.id client Openai_stream.beta_responses op

let speech_stream ?timeout ?retry ?idempotent ?follow_redirects ?headers
    ?on_response ?on_retry ?credentials ?deadline ?on_event client op =
  stream_with ?timeout ?retry ?idempotent ?follow_redirects ?headers
    ?on_response ?on_retry ?credentials ?deadline ?on_item:on_event
    ~whole:Fun.id client Openai_stream.speech op

let transcription_stream ?timeout ?retry ?idempotent ?follow_redirects ?headers
    ?on_response ?on_retry ?credentials ?deadline ?on_event client op =
  stream_with ?timeout ?retry ?idempotent ?follow_redirects ?headers
    ?on_response ?on_retry ?credentials ?deadline ?on_item:on_event
    ~whole:Fun.id client Openai_stream.transcription op

let image_stream ?timeout ?retry ?idempotent ?follow_redirects ?headers
    ?on_response ?on_retry ?credentials ?deadline ?on_event client op =
  stream_with ?timeout ?retry ?idempotent ?follow_redirects ?headers
    ?on_response ?on_retry ?credentials ?deadline ?on_item:on_event
    ~whole:Fun.id client Openai_stream.images op

let image_edit_stream ?timeout ?retry ?idempotent ?follow_redirects ?headers
    ?on_response ?on_retry ?credentials ?deadline ?on_event client op =
  stream_with ?timeout ?retry ?idempotent ?follow_redirects ?headers
    ?on_response ?on_retry ?credentials ?deadline ?on_item:on_event
    ~whole:Fun.id client Openai_stream.image_edits op

(* An agent session: the stream is not read past the event that says the
   session stopped, in case the server keeps it open. *)
let agent_session_stream ?timeout ?retry ?idempotent ?follow_redirects ?headers
    ?on_response ?on_retry ?credentials ?deadline ?on_event client op =
  let exception Stopped of Openai_api.Agents.Session_resource.t in
  let on_item ev =
    Lwt.bind
      (match on_event with Some f -> f ev | None -> Lwt.return_unit)
      (fun () ->
        match Openai_stream.session_end ev with
        | Some session -> Lwt.fail (Stopped session)
        | None -> Lwt.return_unit)
  in
  Lwt.catch
    (fun () ->
      stream_with ?timeout ?retry ?idempotent ?follow_redirects ?headers
        ?on_response ?on_retry ?credentials ?deadline ~on_item ~whole:Fun.id
        client Openai_stream.agent_session op)
    (function Stopped session -> Lwt.return session | e -> Lwt.fail e)

(* Uploads in parts: create, add the parts in order, complete; cancel on
   failure. *)
module U = Openai_api.Uploads

let upload_in_parts ?(part_size = 64_000_000) ?md5 client
    (request : U.Create_upload_request.t) read =
  if part_size < 1 then invalid_arg "Openai_lwt.upload_in_parts: part_size";
  Lwt.bind
    (run client (U.create ~body:request ()))
    (fun (upload : U.Upload.t) ->
      let rec parts offset ids =
        if offset >= request.bytes then Lwt.return (List.rev ids)
        else
          let n = min part_size (request.bytes - offset) in
          Lwt.bind (read n) (fun data ->
              if String.length data <> n then
                invalid_arg
                  (Printf.sprintf
                     "Openai_lwt.upload_in_parts: read %d gave %d bytes" n
                     (String.length data));
              let data =
                Openapi_runtime.Multipart.file ~filename:request.filename
                  ~content_type:"application/octet-stream" data
              in
              Lwt.bind
                (run client
                   (U.add_part ~upload_id:upload.id
                      ~body:(U.Add_part_body.make ~data ())
                      ()))
                (fun (part : U.Upload_part.t) ->
                  parts (offset + n) (part.id :: ids)))
      in
      Lwt.catch
        (fun () ->
          Lwt.bind (parts 0 []) (fun part_ids ->
              run client
                (U.complete ~upload_id:upload.id
                   ~body:(U.Complete_upload_request.make ~part_ids ?md5 ())
                   ())))
        (fun e ->
          Lwt.bind
            (Lwt.catch
               (fun () ->
                 Lwt.map ignore (run client (U.cancel ~upload_id:upload.id ())))
               (fun _ -> Lwt.return_unit))
            (fun () -> Lwt.fail e)))
