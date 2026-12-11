(* The cases of checks/stream, the same for each runner: the requests,
   and how to print what comes back. *)

module A = Openai_api

let cases = [ "stream"; "error"; "cut"; "whole"; "unavailable" ]

let chat_op model =
  A.Chat.create_completion
    ~body:
      (A.Chat.Create_chat_completion_request.make ~model
         ~stream:(model <> "whole")
         ~messages:
           [
             A.Chat.Chat_completion_request_message.make
               ~role:
                 (User
                    (A.Chat.Chat_completion_request_user_message.make
                       ~content:(Text_content "Hi") ()))
               ();
           ]
         ())
    ()

let responses_op model =
  A.Responses.create
    ~body:
      (A.Responses.Create_response.make ~model:(String model)
         ~input:(Text_input "Hi") ~stream:(model <> "whole") ())
    ()

let piece (c : A.Chat.Create_chat_completion_stream_response.t) =
  match c.choices with
  | { delta = { content = Some t; _ }; _ } :: _ -> Printf.sprintf "%S" t
  | [] -> "usage"
  | _ -> "chunk"

let completion (c : A.Chat.Create_chat_completion_response.t) =
  match c.choices with
  | ch :: _ ->
      Printf.sprintf "%S, %s, %s"
        (Option.value ch.message.content ~default:"")
        (A.Chat.Create_chat_completion_response_choices_item_finish_reason
         .to_string ch.finish_reason)
        (match c.usage with
        | Some u -> Printf.sprintf "%d tokens" u.total_tokens
        | None -> "no usage")
  | [] -> "no choice"

let event (e : A.Responses.Response_stream_event.t) =
  match e.type_ with
  | Response_created _ -> "created"
  | Response_output_text_delta d -> Printf.sprintf "%S" d.delta
  | Response_completed _ -> "completed"
  | Other _ -> "other"
  | _ -> "event"

let response (r : A.Responses.Response.t) =
  let text =
    List.concat_map
      (fun (item : A.Responses.Output_item.t) ->
        match item.type_ with
        | Message m ->
            List.filter_map
              (function
                | { A.Responses.Output_message_content.type_ = Output_text t }
                  ->
                    Some t.text
                | _ -> None)
              m.content
        | _ -> [])
      r.output
  in
  Printf.sprintf "%S, %s" (String.concat "" text)
    (match r.status with
    | Some s -> A.Responses.Response_status.to_string s
    | None -> "no status")

(* An error, without the decoder's own words. *)
let error (e : Openapi_runner.error) =
  match e with
  | Status { status; kind; message; _ } ->
      Printf.sprintf "error: %d %s: %s" status
        (Option.value kind ~default:"?")
        message
  | Unexpected { reason; _ } -> "error: unexpected: " ^ reason
  | e -> Format.asprintf "error: %a" Openapi_runner.pp_error e

let line name items result =
  Printf.printf "%-12s %s -> %s\n%!" name
    (String.concat " " (List.rev items))
    result

(* Speech, transcriptions and images. *)

let speech_op model =
  A.Audio.create_speech
    ~body:
      (A.Audio.Create_speech_request.make ~model ~input:"Hi"
         ~voice:(String "alloy")
         ?stream_format:(if model = "whole" then None else Some Sse)
         ())
    ()

let transcription_op model =
  A.Audio.create_transcription
    ~body:
      (A.Audio.Create_transcription_body.make
         ~file:
           (Openapi_runtime.Multipart.file ~filename:"hi.wav"
              ~content_type:"audio/wav" "RIFF")
         ~model ~stream:(model <> "whole") ())
    ()

let image_op model =
  A.Images.create
    ~body:
      (A.Images.Create_image_request.make ~prompt:"A cat" ~model
         ~stream:(model <> "whole") ())
    ()

let image_edit_op model =
  A.Images.create_edit
    ~body:
      (A.Images.Edit_image_body_json_param.make
         ~images:
           [
             A.Images.Image_ref_param.make
               ~image_url:"https://example.com/cat.png" ();
           ]
         ~prompt:"A hat" ~model ~stream:(model <> "whole") ())
    ()

let speech_event (e : A.Audio.Create_speech_response_stream_event.t) =
  match e.type_ with
  | Speech_audio_delta _ -> "audio"
  | Speech_audio_done _ -> "done"
  | Other _ -> "other"

let audio s = Printf.sprintf "%S" s

let transcription_event
    (e : A.Audio.Create_transcription_response_stream_event.t) =
  match e.type_ with
  | Transcript_text_delta d -> Printf.sprintf "%S" d.delta
  | Transcript_text_done _ -> "done"
  | Transcript_text_segment _ -> "segment"
  | Other _ -> "other"

let transcription (t : A.Audio.Create_transcription_response.t) =
  match t with
  | Create_transcription_response_json j ->
      Printf.sprintf "%S, %s" j.text
        (match j.usage with Some _ -> "usage" | None -> "no usage")
  | _ -> "another kind of transcription"

let image_event (e : A.Images.Image_gen_stream_event.t) =
  match e.type_ with
  | Image_generation_partial_image _ -> "partial"
  | Image_generation_completed _ -> "completed"
  | Other _ -> "other"

let image_edit_event (e : A.Images.Image_edit_stream_event.t) =
  match e.type_ with
  | Image_edit_partial_image _ -> "partial"
  | Image_edit_completed _ -> "completed"
  | Other _ -> "other"

let images (r : A.Images.Images_response.t) =
  let data = Option.value r.data ~default:[] in
  Printf.sprintf "%d image%s %s, %s" (List.length data)
    (if List.length data = 1 then "" else "s")
    (String.concat ","
       (List.map
          (fun (i : A.Images.Image.t) -> Option.value i.b64_json ~default:"-")
          data))
    (match r.usage with Some _ -> "usage" | None -> "no usage")

(* Uploads in parts, of 8 bytes: the file's name, its contents, and
   whether the reader gives fewer bytes than asked. *)

let contents = "0123456789abcdefghij"

let upload_cases =
  [
    ("upload", "notes.txt", false);
    ("a part refused", "bad.bin", false);
    ("completion refused", "unfinished.txt", false);
    ("a short read", "short.txt", true);
  ]

let upload_request filename =
  A.Uploads.Create_upload_request.make ~filename ~purpose:Assistants
    ~bytes:(String.length contents) ~mime_type:"text/plain" ()

(* [reader ~short] reads [contents] in order; with [short], the second
   read gives one byte less than asked. *)
let reader ~short =
  let off = ref 0 and reads = ref 0 in
  fun n ->
    incr reads;
    let n = if short && !reads = 2 then n - 1 else n in
    let s = String.sub contents !off n in
    off := !off + n;
    s

let uploaded (u : A.Uploads.Upload.t) =
  match u.file with
  | Some f ->
      Printf.sprintf "%s, file of %s bytes: %S"
        (A.Uploads.Upload_status.to_string u.status)
        (match f.bytes with Some b -> string_of_int b | None -> "?")
        (Option.value f.status_details ~default:"")
  | None -> A.Uploads.Upload_status.to_string u.status

let last_upload_op =
  Openapi_runtime.make ~meth:`GET ~path:"/debug/last-upload"
    ~response:Openapi_runtime.Text ()

let upload_line name result status =
  Printf.printf "%-18s %s (last upload: %s)\n%!" name result status

(* An Invalid_argument's message, without the runner's name. *)
let invalid m =
  match String.index_opt m ':' with
  | Some i ->
      "Invalid_argument:" ^ String.sub m (i + 1) (String.length m - i - 1)
  | None -> "Invalid_argument: " ^ m

(* Agent sessions, picked by their agent_id; [open] goes on after the
   session is idle. *)

let agent_cases = cases @ [ "open" ]

let agent_op agent_id =
  A.Agents.create_session
    ~body:
      (A.Agents.Create_agent_session_params.make
         ~environment:(A.Agents.Environment_param.make ~type_:None ())
         ~agent_id ~stream:(agent_id <> "whole") ())
    ()

let agent_event (e : A.Agents.Session_event.t) =
  match e.type_ with
  | Agent_session_in_progress _ -> "in_progress"
  | Agent_session_turn_output_text_delta d -> Printf.sprintf "%S" d.delta
  | Agent_session_idle _ -> "idle"
  | Error _ -> "error"
  | _ -> "event"

let session (s : A.Agents.Session_resource.t) =
  Printf.sprintf "%s, %s" s.id
    (A.Agents.Session_status_resource.to_string s.status)

let last_agent_stream_op =
  Openapi_runtime.make ~meth:`GET ~path:"/debug/last-agent-stream"
    ~response:Openapi_runtime.Text ()
