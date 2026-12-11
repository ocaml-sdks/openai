(* media_check: streamed speech, its transcription, a streamed image and
   uploads in parts, against the live API, with the key in
   OPENAI_API_KEY. Billed: a short speech, its transcription and one
   low-quality image. The models: OPENAI_CHECK_TTS_MODEL
   (gpt-4o-mini-tts-2025-12-15 by default), OPENAI_CHECK_TRANSCRIBE_MODEL
   (gpt-4o-mini-transcribe) and OPENAI_CHECK_IMAGE_MODEL
   (gpt-image-1-mini). The files that the uploads make are deleted. *)

module A = Openai_api

let ( let* ) = Lwt.bind
let env name default = Option.value (Sys.getenv_opt name) ~default
let tts_model = env "OPENAI_CHECK_TTS_MODEL" "gpt-4o-mini-tts-2025-12-15"

let transcribe_model =
  env "OPENAI_CHECK_TRANSCRIBE_MODEL" "gpt-4o-mini-transcribe"

let image_model = env "OPENAI_CHECK_IMAGE_MODEL" "gpt-image-1-mini"

let report name f =
  Lwt.catch f (function
    | Openai_lwt.Error e ->
        Lwt.return
          (Format.printf "%s: error: %a@." name Openapi_runner.pp_error e)
    | e -> Lwt.fail e)

(* The Content-Type of the response, for [on_response]. *)
let content_type () =
  let ct = ref "none" in
  ( ct,
    fun ~status:_ ~headers ->
      match
        List.find_opt
          (fun (k, _) -> String.lowercase_ascii k = "content-type")
          headers
      with
      | Some (_, v) -> ct := v
      | None -> () )

(* The kinds of a stream's events, in order, with their counts. *)
let kinds l =
  let rec go = function
    | [] -> []
    | k :: rest -> (
        match go rest with
        | (k', n) :: tl when k' = k -> (k, n + 1) :: tl
        | tl -> (k, 1) :: tl)
  in
  String.concat " "
    (List.map
       (fun (k, n) -> if n = 1 then k else Printf.sprintf "%s x%d" k n)
       (go (List.rev l)))

let speech client =
  let events = ref [] in
  let ct, on_response = content_type () in
  let on_event (e : A.Audio.Create_speech_response_stream_event.t) =
    events :=
      (match e.type_ with
      | Speech_audio_delta _ -> "delta"
      | Speech_audio_done _ -> "done"
      | Other _ -> "other")
      :: !events;
    Lwt.return_unit
  in
  let* audio =
    Openai_lwt.speech_stream ~on_response ~on_event client
      (A.Audio.create_speech
         ~body:
           (A.Audio.Create_speech_request.make ~model:tts_model
              ~input:"Hello from OCaml." ~voice:(String "alloy")
              ~response_format:Mp3 ~stream_format:Sse ())
         ())
  in
  Printf.printf "speech_stream: %s, events %s, %d bytes of audio\n%!" !ct
    (kinds !events) (String.length audio);
  Lwt.return audio

let transcription client audio =
  let events = ref [] in
  let ct, on_response = content_type () in
  let on_event (e : A.Audio.Create_transcription_response_stream_event.t) =
    events :=
      (match e.type_ with
      | Transcript_text_delta _ -> "delta"
      | Transcript_text_done _ -> "done"
      | Transcript_text_segment _ -> "segment"
      | Other _ -> "other")
      :: !events;
    Lwt.return_unit
  in
  let* t =
    Openai_lwt.transcription_stream ~on_response ~on_event client
      (A.Audio.create_transcription
         ~body:
           (A.Audio.Create_transcription_body.make
              ~file:
                (Openapi_runtime.Multipart.file ~filename:"speech.mp3"
                   ~content_type:"audio/mpeg" audio)
              ~model:transcribe_model ~stream:true ())
         ())
  in
  Printf.printf "transcription_stream: %s, events %s, %s\n%!" !ct
    (kinds !events)
    (match t with
    | Create_transcription_response_json j ->
        Printf.sprintf "%S, %s" j.text
          (match j.usage with Some _ -> "usage" | None -> "no usage")
    | _ -> "another kind of transcription");
  Lwt.return_unit

let image client =
  let events = ref [] in
  let ct, on_response = content_type () in
  let on_event (e : A.Images.Image_gen_stream_event.t) =
    events :=
      (match e.type_ with
      | Image_generation_partial_image _ -> "partial"
      | Image_generation_completed _ -> "completed"
      | Other _ -> "other")
      :: !events;
    Lwt.return_unit
  in
  let* (r : A.Images.Images_response.t) =
    Openai_lwt.image_stream ~on_response ~on_event client
      (A.Images.create
         ~body:
           (A.Images.Create_image_request.make ~prompt:"A small red circle"
              ~model:image_model ~quality:Low ~size:"1024x1024"
              ~partial_images:1 ~stream:true ())
         ())
  in
  let png (i : A.Images.Image.t) =
    match
      Option.map
        (fun b ->
          Jsont.Json.decode Openapi_runtime.base64
            (Jsont.String (b, Jsont.Meta.none)))
        i.b64_json
    with
    | Some (Ok s) ->
        Printf.sprintf "%d bytes%s" (String.length s)
          (if String.starts_with ~prefix:"\x89PNG" s then ", a PNG" else "")
    | Some (Error e) -> "not base64: " ^ e
    | None -> "no b64_json"
  in
  Printf.printf "image_stream: %s, events %s, %s, %s\n%!" !ct (kinds !events)
    (String.concat "; " (List.map png (Option.value r.data ~default:[])))
    (match r.usage with Some _ -> "usage" | None -> "no usage");
  Lwt.return_unit

let delete client (f : A.Files.Open_ai_file.t option) =
  match f with
  | None -> Lwt.return "no file"
  | Some f ->
      Lwt.catch
        (fun () ->
          Lwt.map
            (fun (d : A.Files.Delete_file_response.t) ->
              if d.deleted then "deleted" else "not deleted")
            (Openai_lwt.run client (A.Files.delete ~file_id:f.id ())))
        (function
          | Openai_lwt.Error e ->
              Lwt.return
                (Format.asprintf "not deleted (%a): delete %s by hand"
                   Openapi_runner.pp_error e f.id)
          | e -> Lwt.fail e)

let request ~bytes =
  A.Uploads.Create_upload_request.make ~filename:"upload-check.txt"
    ~purpose:Assistants ~bytes ~mime_type:"text/plain" ()

(* 20 bytes in parts of 8: the file as uploaded, and its contents if the
   API lets them be downloaded. *)
let upload client =
  let contents = "0123456789abcdefghij" in
  let off = ref 0 in
  let read n =
    let s = String.sub contents !off n in
    off := !off + n;
    Lwt.return s
  in
  let* (u : A.Uploads.Upload.t) =
    Openai_lwt.upload_in_parts ~part_size:8 client
      (request ~bytes:(String.length contents))
      read
  in
  let* downloaded =
    match u.file with
    | None -> Lwt.return "no file"
    | Some f ->
        Lwt.catch
          (fun () ->
            Lwt.map (Printf.sprintf "%S")
              (Openai_lwt.run client (A.Files.download ~file_id:f.id ())))
          (function
            | Openai_lwt.Error e ->
                Lwt.return
                  (Format.asprintf "not downloaded (%a)" Openapi_runner.pp_error
                     e)
            | e -> Lwt.fail e)
  in
  let* deleted = delete client u.file in
  Printf.printf "upload_in_parts: %s, file of %s bytes, %s, %s\n%!"
    (A.Uploads.Upload_status.to_string u.status)
    (match u.file with
    | Some { bytes = Some b; _ } -> string_of_int b
    | _ -> "?")
    downloaded deleted;
  Lwt.return_unit

(* A part sent twice, as after a retry whose first attempt arrived: the
   upload is completed with the second only. *)
let part_twice client =
  let* (u : A.Uploads.Upload.t) =
    Openai_lwt.run client (A.Uploads.create ~body:(request ~bytes:4) ())
  in
  let add data =
    Lwt.map
      (fun (p : A.Uploads.Upload_part.t) -> p.id)
      (Openai_lwt.run client
         (A.Uploads.add_part ~upload_id:u.id
            ~body:
              (A.Uploads.Add_part_body.make
                 ~data:
                   (Openapi_runtime.Multipart.file ~filename:"upload-check.txt"
                      ~content_type:"application/octet-stream" data)
                 ())
            ()))
  in
  let* _first = add "AAAA" in
  let* second = add "BBBB" in
  let* (c : A.Uploads.Upload.t) =
    Lwt.catch
      (fun () ->
        Openai_lwt.run client
          (A.Uploads.complete ~upload_id:u.id
             ~body:
               (A.Uploads.Complete_upload_request.make ~part_ids:[ second ] ())
             ()))
      (fun e ->
        let* _ =
          Lwt.catch
            (fun () ->
              Lwt.map ignore
                (Openai_lwt.run client (A.Uploads.cancel ~upload_id:u.id ())))
            (fun _ -> Lwt.return_unit)
        in
        Lwt.fail e)
  in
  let* deleted = delete client c.file in
  Printf.printf "a part sent twice: %s, file of %s bytes, %s\n%!"
    (A.Uploads.Upload_status.to_string c.status)
    (match c.file with
    | Some { bytes = Some b; _ } -> string_of_int b
    | _ -> "?")
    deleted;
  Lwt.return_unit

let () =
  let client = Openai_lwt.Client.from_env () in
  Lwt_main.run
    (let* () =
       report "speech and transcription" (fun () ->
           let* audio = speech client in
           transcription client audio)
     in
     let* () = report "image_stream" (fun () -> image client) in
     let* () = report "upload_in_parts" (fun () -> upload client) in
     report "a part sent twice" (fun () -> part_twice client))
