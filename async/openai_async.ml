include Openapi_async.Make (Openai_api.Api)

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
  let open Async_kernel in
  let exception Stopped of Openai_api.Agents.Session_resource.t in
  let on_item ev =
    Deferred.bind
      (match on_event with Some f -> f ev | None -> return ())
      ~f:(fun () ->
        match Openai_stream.session_end ev with
        | Some session -> raise (Stopped session)
        | None -> return ())
  in
  Deferred.bind
    (Monitor.try_with ~extract_exn:true (fun () ->
         stream_with ?timeout ?retry ?idempotent ?follow_redirects ?headers
           ?on_response ?on_retry ?credentials ?deadline ~on_item ~whole:Fun.id
           client Openai_stream.agent_session op))
    ~f:(function
      | Ok session -> return session
      | Error (Stopped session) -> return session
      | Error e -> raise e)

(* Uploads in parts: create, add the parts in order, complete; cancel on
   failure. *)
module U = Openai_api.Uploads

let upload_in_parts ?(part_size = 64_000_000) ?md5 client
    (request : U.Create_upload_request.t) read =
  let open Async_kernel in
  if part_size < 1 then invalid_arg "Openai_async.upload_in_parts: part_size";
  Deferred.bind
    (run client (U.create ~body:request ()))
    ~f:(fun (upload : U.Upload.t) ->
      let rec parts offset ids =
        if offset >= request.bytes then return (List.rev ids)
        else
          let n = min part_size (request.bytes - offset) in
          Deferred.bind (read n) ~f:(fun data ->
              if String.length data <> n then
                invalid_arg
                  (Printf.sprintf
                     "Openai_async.upload_in_parts: read %d gave %d bytes" n
                     (String.length data));
              let data =
                Openapi_runtime.Multipart.file ~filename:request.filename
                  ~content_type:"application/octet-stream" data
              in
              Deferred.bind
                (run client
                   (U.add_part ~upload_id:upload.id
                      ~body:(U.Add_part_body.make ~data ())
                      ()))
                ~f:(fun (part : U.Upload_part.t) ->
                  parts (offset + n) (part.id :: ids)))
      in
      Deferred.bind
        (Monitor.try_with ~extract_exn:true (fun () ->
             Deferred.bind (parts 0 []) ~f:(fun part_ids ->
                 run client
                   (U.complete ~upload_id:upload.id
                      ~body:(U.Complete_upload_request.make ~part_ids ?md5 ())
                      ()))))
        ~f:(function
          | Ok v -> return v
          | Error e ->
              Deferred.bind
                (Monitor.try_with (fun () ->
                     run client (U.cancel ~upload_id:upload.id ())))
                ~f:(fun _ -> raise e)))
