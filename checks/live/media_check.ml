(* media_check: streamed speech, its transcription, a streamed image and
   uploads in parts, against the live API, with the key in
   OPENAI_API_KEY. Billed: a short speech, its transcription and one
   low-quality image. The models are those of OPENAI_CHECK_TTS_MODEL,
   OPENAI_CHECK_TRANSCRIBE_MODEL and OPENAI_CHECK_IMAGE_MODEL, or else
   the first of [tts_models], [transcribe_models] and [image_models]
   below that the account lists. The files that the uploads make are
   deleted. *)

module A = Openai_api

let ( let* ) = Lwt.bind

(* The models tried, in order ([tts-1] cannot stream events, nor can
   [whisper-1]). *)
let tts_models = [ "gpt-4o-mini-tts-2025-12-15"; "gpt-4o-mini-tts" ]

let transcribe_models =
  [ "gpt-4o-mini-transcribe"; "gpt-4o-transcribe"; "gpt-transcribe" ]

let image_models =
  [ "gpt-image-1-mini"; "gpt-image-1"; "gpt-image-1.5"; "gpt-image-2" ]

(* The model of [var], or the first of [preferred] that [available]
   has, or else the first of [preferred]. *)
let pick var preferred available =
  match Sys.getenv_opt var with
  | Some m -> m
  | None -> (
      match List.find_opt (fun m -> List.mem m available) preferred with
      | Some m -> m
      | None -> List.hd preferred)

let report name f =
  Lwt.catch f (function
    | Openai_lwt.Error (Unexpected { body; _ } as e) ->
        (* The data that did not decode, to see what came. *)
        Lwt.return
          (Format.printf "%s: error: %a@.  data: %S@." name
             Openapi_runner.pp_error e
             (if String.length body > 300 then String.sub body 0 300 ^ "..."
              else body))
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

let speech client ~model =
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
    Openai_lwt.speech_stream ~on_event
      (Openai_lwt.Client.with_ ~on_response client)
      (A.Audio.create_speech
         ~body:
           (A.Audio.Create_speech_request.make ~model ~input:"Hello from OCaml."
              ~voice:(String "alloy") ~response_format:Mp3 ~stream_format:Sse ())
         ())
  in
  Printf.printf "speech_stream (%s): %s, events %s, %d bytes of audio\n%!" model
    !ct (kinds !events) (String.length audio);
  Lwt.return audio

let transcription client ~model audio =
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
    Openai_lwt.transcription_stream ~on_event
      (Openai_lwt.Client.with_ ~on_response client)
      (A.Audio.create_transcription
         ~body:
           (A.Audio.Create_transcription_body.make
              ~file:
                (Openapi_runtime.Multipart.file ~filename:"speech.mp3"
                   ~content_type:"audio/mpeg" audio)
              ~model ~stream:true ())
         ())
  in
  Printf.printf "transcription_stream (%s): %s, events %s, %s\n%!" model !ct
    (kinds !events)
    (match t with
    | Create_transcription_response_json j ->
        Printf.sprintf "%S, %s" j.text
          (match j.usage with Some _ -> "usage" | None -> "no usage")
    | _ -> "another kind of transcription");
  Lwt.return_unit

let image client ~model =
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
    Openai_lwt.image_stream ~on_event
      (Openai_lwt.Client.with_ ~on_response client)
      (A.Images.create
         ~body:
           (A.Images.Create_image_request.make ~prompt:"A small red circle"
              ~model ~quality:Low ~size:"1024x1024" ~partial_images:1
              ~stream:true ())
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
  Printf.printf "image_stream (%s): %s, events %s, %s, %s\n%!" model !ct
    (kinds !events)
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

(* A part sent twice, as after a retry whose first attempt arrived:
   the API refuses the parts beyond the upload's size. *)
let part_twice client =
  let* (u : A.Uploads.Upload.t) =
    Openai_lwt.run client (A.Uploads.create ~body:(request ~bytes:4) ())
  in
  let add () =
    Openai_lwt.run client
      (A.Uploads.add_part ~upload_id:u.id
         ~body:
           (A.Uploads.Add_part_body.make
              ~data:
                (Openapi_runtime.Multipart.file ~filename:"upload-check.txt"
                   ~content_type:"application/octet-stream" "AAAA")
              ())
         ())
  in
  let* _ = add () in
  let* again =
    Lwt.catch
      (fun () -> Lwt.map (fun _ -> "accepted") (add ()))
      (function
        | Openai_lwt.Error (Status { code = Some c; _ }) ->
            Lwt.return ("refused, " ^ c)
        | Openai_lwt.Error e ->
            Lwt.return
              (Format.asprintf "refused (%a)" Openapi_runner.pp_error e)
        | e -> Lwt.fail e)
  in
  let* (c : A.Uploads.Upload.t) =
    Openai_lwt.run client (A.Uploads.cancel ~upload_id:u.id ())
  in
  Printf.printf "a part sent twice: the second time %s; the upload %s\n%!" again
    (A.Uploads.Upload_status.to_string c.status);
  Lwt.return_unit

let () =
  let client = Openai_lwt.Client.from_env () in
  Lwt_main.run
    (let* available =
       Lwt.catch
         (fun () ->
           Lwt.map
             (fun (r : A.Models.List_models_response.t) ->
               List.map (fun (m : A.Models.Model.t) -> m.id) r.data)
             (Openai_lwt.run client (A.Models.list ())))
         (function Openai_lwt.Error _ -> Lwt.return [] | e -> Lwt.fail e)
     in
     let* () =
       report "speech and transcription" (fun () ->
           let* audio =
             speech client
               ~model:(pick "OPENAI_CHECK_TTS_MODEL" tts_models available)
           in
           transcription client
             ~model:
               (pick "OPENAI_CHECK_TRANSCRIBE_MODEL" transcribe_models available)
             audio)
     in
     let* () =
       report "image_stream" (fun () ->
           image client
             ~model:(pick "OPENAI_CHECK_IMAGE_MODEL" image_models available))
     in
     let* () = report "upload_in_parts" (fun () -> upload client) in
     report "a part sent twice" (fun () -> part_twice client))
