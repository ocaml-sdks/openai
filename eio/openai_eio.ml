include Openapi_eio.Make (Openai_api.Api)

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
    Option.iter (fun f -> f ev) on_event;
    match Openai_stream.session_end ev with
    | Some session -> raise (Stopped session)
    | None -> ()
  in
  try
    stream_with ?timeout ?retry ?idempotent ?follow_redirects ?headers
      ?on_response ?on_retry ?credentials ?deadline ~on_item ~whole:Fun.id
      client Openai_stream.agent_session op
  with Stopped session -> session

(* Uploads in parts: create, add the parts in order, complete; cancel on
   failure. *)
module U = Openai_api.Uploads

let upload_in_parts ?(part_size = 64_000_000) ?md5 client
    (request : U.Create_upload_request.t) read =
  if part_size < 1 then invalid_arg "Openai_eio.upload_in_parts: part_size";
  let (upload : U.Upload.t) = run client (U.create ~body:request ()) in
  let rec parts offset ids =
    if offset >= request.bytes then List.rev ids
    else
      let n = min part_size (request.bytes - offset) in
      let data = read n in
      if String.length data <> n then
        invalid_arg
          (Printf.sprintf "Openai_eio.upload_in_parts: read %d gave %d bytes" n
             (String.length data));
      let data =
        Openapi_runtime.Multipart.file ~filename:request.filename
          ~content_type:"application/octet-stream" data
      in
      let (part : U.Upload_part.t) =
        run client
          (U.add_part ~upload_id:upload.id
             ~body:(U.Add_part_body.make ~data ())
             ())
      in
      parts (offset + n) (part.id :: ids)
  in
  match
    let part_ids = parts 0 [] in
    run client
      (U.complete ~upload_id:upload.id
         ~body:(U.Complete_upload_request.make ~part_ids ?md5 ())
         ())
  with
  | completed -> completed
  | exception (Eio.Cancel.Cancelled _ as e) -> raise e
  | exception e ->
      let bt = Printexc.get_raw_backtrace () in
      (try ignore (run client (U.cancel ~upload_id:upload.id ())) with
      | Eio.Cancel.Cancelled _ as c -> raise c
      | _ -> ());
      Printexc.raise_with_backtrace e bt
