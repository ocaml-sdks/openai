(* Streams as the API sends them, fed in pieces of 7 bytes (so that events
   are cut anywhere), and what they make. The response stream is the
   example of OpenAI's specification (data/responses.sse); the chat
   chunks follow its example too. *)

module R = Openapi_runner
module A = Openai_api

let chunks n s =
  let rec go i acc =
    if i >= String.length s then List.rev acc
    else go (i + n) (String.sub s i (min n (String.length s - i)) :: acc)
  in
  go 0 []

let json codec v =
  match Jsont_bytesrw.encode_string codec v with Ok s -> s | Error e -> e

(* [run decoder body] feeds [body] in pieces: the items, and the result or
   the error. *)
let run decoder body =
  let (d : _ R.Stream.t) = decoder () in
  match
    let items = List.concat_map d.feed (chunks 7 body) in
    let items = items @ d.finish () in
    (items, d.result ())
  with
  | v -> Ok v
  | exception R.Error (R.Status { status; kind; message; code; _ }) ->
      Error
        (Printf.sprintf "Status %d, %s: %s%s" status
           (Option.value kind ~default:"?")
           message
           (match code with Some c -> " (code " ^ c ^ ")" | None -> ""))
  | exception R.Error (R.Unexpected { reason; _ }) ->
      (* The decoders' own reasons, not jsont's messages. *)
      Error
        ("Unexpected"
        ^
        if String.starts_with ~prefix:"the stream" reason then ": " ^ reason
        else ", data that does not decode")

let data l =
  String.concat "" (List.map (fun j -> "data: " ^ j ^ "\n\n") l)
  ^ "data: [DONE]\n\n"

let chunk ?(extra = "") choices =
  Printf.sprintf
    {|{"id":"chatcmpl-123","object":"chat.completion.chunk","created":1694268190,"model":"gpt-6.2-astra","system_fingerprint":"fp_44709d6fcb","choices":[%s]%s}|}
    (String.concat "," choices)
    extra

let choice ?(i = 0) ?(finish = "null") delta =
  Printf.sprintf {|{"index":%d,"delta":%s,"logprobs":null,"finish_reason":%s}|}
    i delta finish

let chat name body =
  match run Openai_stream.chat body with
  | Ok (chunks, c) ->
      Printf.printf "%s: %d chunks\n  %s\n" name (List.length chunks)
        (json A.Chat.Create_chat_completion_response.jsont c)
  | Error e -> Printf.printf "%s: %s\n" name e

let () =
  chat "chat, text in pieces, with usage"
    (data
       [
         chunk [ choice {|{"role":"assistant","content":""}|} ];
         chunk [ choice {|{"content":"Hello"}|} ];
         chunk [ choice {|{"content":" there"}|} ];
         chunk [ choice ~finish:{|"stop"|} {|{}|} ];
         chunk
           ~extra:
             {|,"usage":{"prompt_tokens":9,"completion_tokens":2,"total_tokens":11}|}
           [];
       ]);
  chat "chat, two tool calls, their arguments in pieces"
    (data
       [
         chunk
           [
             choice
               {|{"role":"assistant","content":null,"tool_calls":[{"index":0,"id":"call_1","type":"function","function":{"name":"get_weather","arguments":""}}]}|};
           ];
         chunk
           [
             choice
               {|{"tool_calls":[{"index":0,"function":{"arguments":"{\"city\":"}}]}|};
           ];
         chunk
           [
             choice
               {|{"tool_calls":[{"index":0,"function":{"arguments":"\"Paris\"}"}}]}|};
           ];
         chunk
           [
             choice
               {|{"tool_calls":[{"index":1,"id":"call_2","type":"function","function":{"name":"get_time","arguments":"{}"}}]}|};
           ];
         chunk [ choice ~finish:{|"tool_calls"|} {|{}|} ];
       ]);
  chat "chat, two choices, interleaved"
    (data
       [
         chunk
           [
             choice ~i:0 {|{"role":"assistant","content":"A"}|};
             choice ~i:1 {|{"role":"assistant","content":"B"}|};
           ];
         chunk [ choice ~i:1 {|{"content":"b"}|} ];
         chunk [ choice ~i:0 {|{"content":"a"}|} ];
         chunk
           [
             choice ~i:0 ~finish:{|"stop"|} {|{}|};
             choice ~i:1 ~finish:{|"length"|} {|{}|};
           ];
       ]);
  chat "chat, a refusal"
    (data
       [
         chunk [ choice {|{"role":"assistant","content":null,"refusal":""}|} ];
         chunk [ choice {|{"refusal":"I can't"}|} ];
         chunk [ choice {|{"refusal":" help with that."}|} ];
         chunk [ choice ~finish:{|"stop"|} {|{}|} ];
       ]);
  chat "chat, an error in the stream"
    ("data: "
    ^ chunk [ choice {|{"role":"assistant","content":"Hi"}|} ]
    ^ "\n\n"
    ^ {|data: {"error":{"message":"The server had an error.","type":"server_error","param":null,"code":null}}|}
    ^ "\n\n");
  chat "chat, ended before [DONE]"
    ("data: "
    ^ chunk [ choice {|{"role":"assistant","content":"Hi"}|} ]
    ^ "\n\n");
  chat "chat, a chunk that does not decode"
    (data [ {|{"id":"chatcmpl-123","choices":"no"}|} ])

(* Responses. *)

let read f = In_channel.with_open_bin f In_channel.input_all
let example = read "data/responses.sse"

let event_name (e : A.Responses.Response_stream_event.t) =
  match e.type_ with
  | Response_created _ -> "created"
  | Response_in_progress _ -> "in_progress"
  | Response_output_item_added _ -> "output_item.added"
  | Response_output_item_done _ -> "output_item.done"
  | Response_content_part_added _ -> "content_part.added"
  | Response_content_part_done _ -> "content_part.done"
  | Response_output_text_delta d ->
      Printf.sprintf "output_text.delta %S" d.delta
  | Response_output_text_done _ -> "output_text.done"
  | Response_completed _ -> "completed"
  | Response_incomplete _ -> "incomplete"
  | Other _ -> "other"
  | _ -> "another"

let output_text (r : A.Responses.Response.t) =
  let j = json A.Responses.Response.jsont r in
  match Openapi_runtime.decode_json Jsont.json j with
  | Ok j ->
      let mem k = function
        | Jsont.Object (ms, _) ->
            List.find_map (fun ((n, _), v) -> if n = k then Some v else None) ms
        | _ -> None
      in
      let texts =
        match mem "output" j with
        | Some (Jsont.Array (items, _)) ->
            List.concat_map
              (fun item ->
                match mem "content" item with
                | Some (Jsont.Array (parts, _)) ->
                    List.filter_map
                      (fun p ->
                        match mem "text" p with
                        | Some (Jsont.String (s, _)) -> Some s
                        | _ -> None)
                      parts
                | _ -> [])
              items
        | _ -> []
      in
      let status =
        match mem "status" j with Some (Jsont.String (s, _)) -> s | _ -> "?"
      in
      Printf.sprintf "status %s, text %S" status (String.concat "" texts)
  | Error e -> e

let responses name body =
  match run Openai_stream.responses body with
  | Ok (events, r) ->
      Printf.printf "%s: %s\n  %s\n" name
        (String.concat ", " (List.map event_name events))
        (output_text r)
  | Error e -> Printf.printf "%s: %s\n" name e

(* The example with its last event replaced. *)
let ending_with last =
  let i =
    let rec find i =
      if String.sub example i 25 = "event: response.completed" then i
      else find (i + 1)
    in
    find 0
  in
  String.sub example 0 i ^ last

let replace ~sub ~by s =
  let n = String.length sub in
  let rec go i =
    if i + n > String.length s then s
    else if String.sub s i n = sub then
      String.sub s 0 i ^ by ^ String.sub s (i + n) (String.length s - i - n)
    else go (i + 1)
  in
  go 0

let () =
  responses "responses, the specification's example" example;
  let completed =
    String.sub example
      (String.length (ending_with ""))
      (String.length example - String.length (ending_with ""))
  in
  responses "responses, incomplete"
    (ending_with
       (replace
          ~sub:{|"status":"completed","error":null,"incomplete_details":null|}
          ~by:
            {|"status":"incomplete","error":null,"incomplete_details":{"reason":"max_output_tokens"}|}
          (replace ~sub:"response.completed" ~by:"response.incomplete"
             (replace ~sub:"response.completed" ~by:"response.incomplete"
                completed))));
  responses "responses, failed"
    (ending_with
       {|event: response.failed
data: {"type":"response.failed","response":{"id":"resp_1","object":"response","status":"failed","error":{"code":"server_error","message":"The model failed."}},"sequence_number":20}

|});
  responses "responses, an error event"
    (ending_with
       {|event: error
data: {"type":"error","code":"rate_limit_exceeded","message":"Slow down.","param":null,"sequence_number":20}

|});
  responses "responses, ended before the response" (ending_with "");
  responses "responses, an event of a new type"
    (replace ~sub:"event: response.output_text.done"
       ~by:
         "event: response.future\n\
          data: {\"type\":\"response.future\",\"sequence_number\":5}\n\n\
          event: response.output_text.done"
       example)

(* Speech, transcriptions and images, from the examples of the
   specification's events (with base64 that decodes). *)

let events l =
  String.concat ""
    (List.map
       (fun j ->
         let t =
           match Openapi_runtime.decode_json Jsont.json j with
           | Ok (Jsont.Object (ms, _)) ->
               List.find_map
                 (function
                   | ("type", _), Jsont.String (s, _) -> Some s | _ -> None)
                 ms
           | _ -> None
         in
         Printf.sprintf "event: %s\ndata: %s\n\n"
           (Option.value t ~default:"?")
           j)
       l)

(* An agent session, with the members that the specification requires. *)
let session status =
  Printf.sprintf
    {|{"id":"sess_123","object":"agent.session","created_at":1780000000,"last_active_at":1780000060,"status":"%s","required_actions":[],"error":null,"metadata":{},"vault_ids":[],"spend_control":{"limit":null,"consumed":12},"agent":{"id":"agent_123","name":null,"model":"gpt-6.2","reasoning":{"effort":"low","summary":null},"text":{"format":{"type":"text"},"verbosity":"medium"},"service_tier":"auto","instructions":null,"tools":[],"multi_agent":{"enabled":false,"max_concurrent_subagents":null}},"environment":{"type":"none"},"usage":{"input_tokens":20,"input_tokens_details":{"cached_tokens":0},"output_tokens":5,"output_tokens_details":{"reasoning_tokens":0},"total_tokens":25}}|}
    status

let session_event kind status =
  Printf.sprintf {|{"type":"%s","event_id":"evt_9","session":%s}|} kind
    (session status)

let text_delta =
  {|{"type":"agent.session.turn.output_text.delta","event_id":"evt_2","session_id":"sess_123","turn_id":"turn_1","item_id":"msg_1","output_index":0,"content_index":0,"delta":"Hello"}|}

let session_error =
  {|{"type":"error","event_id":"evt_3","session_id":"sess_123","error":{"type":"server_error","code":"turn_failed","message":"The turn failed.","param":null}}|}

let show name decoder print body =
  match run decoder body with
  | Ok (items, r) ->
      Printf.printf "%s: %d events\n  %s\n" name (List.length items) (print r)
  | Error e -> Printf.printf "%s: %s\n" name e

let error_event =
  {|{"type":"error","error":{"message":"The server had an error.","type":"server_error","code":null}}|}

let speech_delta b =
  Printf.sprintf {|{"type":"speech.audio.delta","audio":"%s"}|} b

let speech_done =
  {|{"type":"speech.audio.done","usage":{"input_tokens":14,"output_tokens":101,"total_tokens":115}}|}

let transcript_delta = {|{"type":"transcript.text.delta","delta":" wonderful"}|}

let transcript_segment =
  {|{"type":"transcript.text.segment","id":"seg_002","start":5.2,"end":12.8,"text":"Hi, I need help with diarization.","speaker":"A"}|}

let transcript_done =
  {|{"type":"transcript.text.done","text":"I see skies of blue and clouds of white, the bright blessed days, the dark sacred nights, and I think to myself, what a wonderful world.","usage":{"type":"tokens","input_tokens":14,"input_token_details":{"text_tokens":10,"audio_tokens":4},"output_tokens":31,"total_tokens":45}}|}

let image kind ?(b64 = "aW1hZ2U=") ?(index = "") ?(usage = true) () =
  Printf.sprintf
    {|{"type":"%s","b64_json":"%s","created_at":1620000000,"size":"1024x1024","quality":"high","background":"transparent","output_format":"png"%s%s}|}
    kind b64 index
    (if usage then
       {|,"usage":{"total_tokens":100,"input_tokens":50,"output_tokens":50,"input_tokens_details":{"text_tokens":10,"image_tokens":40}}|}
     else "")

let partial kind =
  image kind ~index:{|,"partial_image_index":0|} ~usage:false ()

let () =
  let speech name l =
    show name Openai_stream.speech (Printf.sprintf "%S") (events l)
  in
  speech "speech, two pieces of audio"
    [ speech_delta "aGVsbG8g"; speech_delta "d29ybGQ="; speech_done ];
  show "speech, then [DONE]" Openai_stream.speech (Printf.sprintf "%S")
    (events [ speech_delta "aGVsbG8g"; speech_delta "d29ybGQ="; speech_done ]
    ^ "data: [DONE]\n\n");
  speech "speech, ended before speech.audio.done" [ speech_delta "aGVsbG8g" ];
  speech "speech, audio that is not base64"
    [ speech_delta "base64-encoded-audio-data" ];
  speech "speech, an error event" [ speech_delta "aGVsbG8g"; error_event ];
  let transcription name l =
    show name Openai_stream.transcription
      (json A.Audio.Create_transcription_response.jsont)
      (events l)
  in
  transcription "transcription, pieces, a segment, then the text"
    [ transcript_delta; transcript_segment; transcript_done ];
  transcription "transcription, ended before transcript.text.done"
    [ transcript_delta ];
  transcription "transcription, an error event"
    [ transcript_delta; error_event ];
  let images name decoder l =
    show name decoder (json A.Images.Images_response.jsont) (events l)
  in
  let agent name l =
    show name Openai_stream.agent_session
      (fun (s : A.Agents.Session_resource.t) ->
        Printf.sprintf "%s, %s" s.id
          (json A.Agents.Session_status_resource.jsont s.status))
      (events l)
  in
  agent "agent session, text, then idle; an event after it left out"
    [
      text_delta;
      session_event "agent.session.idle" "idle";
      session_event "agent.session.in_progress" "in_progress";
    ];
  agent "agent session, waiting for tool results"
    [
      text_delta;
      session_event "agent.session.requires_action" "requires_action";
    ];
  agent "agent session, at its spending limit"
    [ session_event "agent.session.budget_reached" "budget_reached" ];
  agent "agent session, failed: a result"
    [ session_error; session_event "agent.session.failed" "failed" ];
  agent "agent session, a turn failed, then idle"
    [ text_delta; session_error; session_event "agent.session.idle" "idle" ];
  agent "agent session, ended after an error" [ text_delta; session_error ];
  agent "agent session, ended before it stopped" [ text_delta ];
  images "images, a partial image, then the image" Openai_stream.images
    [
      partial "image_generation.partial_image";
      image "image_generation.completed" ();
    ];
  images "images, two images: no usage" Openai_stream.images
    [
      image "image_generation.completed" ();
      image "image_generation.completed" ~b64:"c2Vjb25k" ();
    ];
  images "images, ended before image_generation.completed" Openai_stream.images
    [ partial "image_generation.partial_image" ];
  images "images, an error event" Openai_stream.images
    [ partial "image_generation.partial_image"; error_event ];
  images "image edits, a partial image, then the image"
    Openai_stream.image_edits
    [ partial "image_edit.partial_image"; image "image_edit.completed" () ]
