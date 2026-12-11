(* A chat completion is rebuilt as JSON, as the chunks give it, and
   decoded at the end: a JSON value follows any member that the
   specification adds. The rules are those of OpenAI's Python SDK
   (ChatCompletionStreamState). *)

module R = Openapi_runner
module A = Openai_api

type json = Jsont.json

let meta = Jsont.Meta.none

let mem k = function
  | Jsont.Object (ms, _) ->
      List.find_map (fun ((n, _), v) -> if n = k then Some v else None) ms
  | _ -> None

let str k j =
  match mem k j with Some (Jsont.String (s, _)) -> Some s | _ -> None

let present k j =
  match mem k j with None | Some (Jsont.Null _) -> None | Some v -> Some v

let string s = Jsont.String (s, meta)
let null = Jsont.Null ((), meta)
let obj ms = Jsont.Object (List.map (fun (k, v) -> ((k, meta), v)) ms, meta)
let arr l = Jsont.Array (l, meta)

(* The first 64 KiB of a body, as the runners' errors keep. *)
let body s =
  if String.length s <= R.max_error_body then s
  else String.sub s 0 R.max_error_body

let unexpected ~reason data =
  R.Error (R.Unexpected { status = 200; reason; body = body data })

(* An error that the stream reports, from an object with [message] and
   [type] or [code]: a chat chunk's [error], or the Responses API's
   [error] event, whose own [type] is ["error"]. *)
let stream_error data e =
  R.Error
    (R.Status
       {
         status = 200;
         kind =
           (match str "type" e with
           | Some t when t <> "error" -> Some t
           | _ -> str "code" e);
         message = Option.value (str "message" e) ~default:"error event";
         code = str "code" e;
         param = str "param" e;
         details = [];
         body = body data;
       })

let parse data =
  match Openapi_runtime.decode_json Jsont.json data with
  | Ok j -> j
  | Error reason -> raise (unexpected ~reason data)

let typed jsont data =
  match Openapi_runtime.decode_json jsont data with
  | Ok v -> v
  | Error reason -> raise (unexpected ~reason data)

let to_string j =
  match Jsont_bytesrw.encode_string Jsont.json j with
  | Ok t -> t
  | Error e -> failwith e

(* Chat completions. *)

type tool_call = {
  mutable id : json;
  mutable kind : json;
  name : Buffer.t;
  arguments : Buffer.t;
}

type choice = {
  mutable role : json;
  mutable content : Buffer.t option;
  mutable refusal : Buffer.t option;
  tool_calls : (int, tool_call) Hashtbl.t;
  mutable finish_reason : json;
  mutable logprobs : (json list * json list) option; (* content, refusal *)
}

type chat = {
  mutable first : json option; (* the first chunk, for id, created, model... *)
  mutable usage : json;
  mutable last : json option;
      (* the last chunk, for system_fingerprint and service_tier *)
  choices : (int, choice) Hashtbl.t;
}

let add_piece field j =
  match present field j with
  | Some (Jsont.String (s, _)) -> (
      fun b ->
        match b with
        | Some b ->
            Buffer.add_string b s;
            Some b
        | None ->
            let b = Buffer.create 256 in
            Buffer.add_string b s;
            Some b)
  | _ -> Fun.id

let int_of = function Jsont.Number (f, _) -> Some (int_of_float f) | _ -> None
let list_of = function Some (Jsont.Array (l, _)) -> l | _ -> []

let add_choice st c =
  let index = Option.value (Option.bind (mem "index" c) int_of) ~default:0 in
  let ch =
    match Hashtbl.find_opt st.choices index with
    | Some ch -> ch
    | None ->
        let ch =
          {
            role = null;
            content = None;
            refusal = None;
            tool_calls = Hashtbl.create 4;
            finish_reason = null;
            logprobs = None;
          }
        in
        Hashtbl.replace st.choices index ch;
        ch
  in
  (match mem "delta" c with
  | Some d ->
      (match present "role" d with Some r -> ch.role <- r | None -> ());
      ch.content <- add_piece "content" d ch.content;
      ch.refusal <- add_piece "refusal" d ch.refusal;
      List.iter
        (fun t ->
          let i =
            Option.value (Option.bind (mem "index" t) int_of) ~default:0
          in
          let tc =
            match Hashtbl.find_opt ch.tool_calls i with
            | Some tc -> tc
            | None ->
                let tc =
                  {
                    id = null;
                    kind = string "function";
                    name = Buffer.create 32;
                    arguments = Buffer.create 256;
                  }
                in
                Hashtbl.replace ch.tool_calls i tc;
                tc
          in
          (match present "id" t with Some v -> tc.id <- v | None -> ());
          (match present "type" t with Some v -> tc.kind <- v | None -> ());
          match mem "function" t with
          | Some f ->
              (match str "name" f with
              | Some n -> Buffer.add_string tc.name n
              | None -> ());
              Option.iter (Buffer.add_string tc.arguments) (str "arguments" f)
          | None -> ())
        (list_of (mem "tool_calls" d))
  | None -> ());
  (match present "finish_reason" c with
  | Some r -> ch.finish_reason <- r
  | None -> ());
  match present "logprobs" c with
  | Some l ->
      let content, refusal = Option.value ch.logprobs ~default:([], []) in
      ch.logprobs <-
        Some
          ( content @ list_of (present "content" l),
            refusal @ list_of (present "refusal" l) )
  | None -> ()

let add_chunk st data =
  let j = parse data in
  (match present "error" j with
  | Some e when mem "choices" j = None -> raise (stream_error data e)
  | _ -> ());
  if st.first = None then st.first <- Some j;
  st.last <- Some j;
  (match present "usage" j with Some u -> st.usage <- u | None -> ());
  List.iter (add_choice st) (list_of (mem "choices" j))

let completion st =
  match st.first with
  | None -> raise (unexpected ~reason:"the stream ended without a chunk" "")
  | Some first ->
      let n = Hashtbl.fold (fun i _ n -> max n (i + 1)) st.choices 0 in
      let choice i =
        Option.map
          (fun ch ->
            let text = function
              | Some b -> string (Buffer.contents b)
              | None -> null
            in
            let tool_calls =
              let m =
                Hashtbl.fold (fun i _ n -> max n (i + 1)) ch.tool_calls 0
              in
              List.filter_map
                (fun i ->
                  Option.map
                    (fun tc ->
                      obj
                        [
                          ("id", tc.id);
                          ("type", tc.kind);
                          ( "function",
                            obj
                              [
                                ("name", string (Buffer.contents tc.name));
                                ( "arguments",
                                  string (Buffer.contents tc.arguments) );
                              ] );
                        ])
                    (Hashtbl.find_opt ch.tool_calls i))
                (List.init m Fun.id)
            in
            let message =
              obj
                ([
                   ( "role",
                     match ch.role with
                     | Jsont.Null _ -> string "assistant"
                     | r -> r );
                   ("content", text ch.content);
                   ("refusal", text ch.refusal);
                 ]
                @
                if tool_calls = [] then []
                else [ ("tool_calls", arr tool_calls) ])
            in
            let logprobs =
              match ch.logprobs with
              | Some (c, r) -> obj [ ("content", arr c); ("refusal", arr r) ]
              | None -> null
            in
            obj
              [
                ("index", Jsont.Number (float_of_int i, meta));
                ("message", message);
                ("finish_reason", ch.finish_reason);
                ("logprobs", logprobs);
              ])
          (Hashtbl.find_opt st.choices i)
      in
      let last = Option.value st.last ~default:first in
      let opt k =
        match present k last with Some v -> [ (k, v) ] | None -> []
      in
      let get k = Option.value (mem k first) ~default:null in
      let j =
        obj
          ([
             ("id", get "id");
             ("object", string "chat.completion");
             ("created", get "created");
             ("model", get "model");
             ("choices", arr (List.filter_map choice (List.init n Fun.id)));
           ]
          @ opt "system_fingerprint" @ opt "service_tier"
          @ match st.usage with Jsont.Null _ -> [] | u -> [ ("usage", u) ])
      in
      let text = to_string j in
      typed A.Chat.Create_chat_completion_response.jsont text

let chat () =
  let st =
    { first = None; usage = null; last = None; choices = Hashtbl.create 2 }
  in
  R.Stream.sse ~stop:"[DONE]" (fun (e : Openapi_runtime.Sse.event) ->
      add_chunk st e.data;
      Some (typed A.Chat.Create_chat_completion_stream_response.jsont e.data))
  |> R.Stream.map (fun stopped ->
      if not stopped then
        raise (unexpected ~reason:"the stream ended before [DONE]" "")
      else completion st)

(* Responses. *)

let responses_with event_jsont response_jsont () =
  let final = ref None in
  R.Stream.sse (fun (e : Openapi_runtime.Sse.event) ->
      let j = parse e.data in
      (match str "type" j with
      | Some "error" -> raise (stream_error e.data j)
      | Some "response.failed" ->
          let error = Option.bind (present "response" j) (present "error") in
          raise
            (stream_error e.data
               (Option.value error
                  ~default:(obj [ ("message", string "the response failed") ])))
      | Some ("response.completed" | "response.incomplete") ->
          final := present "response" j
      | _ -> ());
      Some (typed event_jsont e.data))
  |> R.Stream.map (fun _ ->
      match !final with
      | Some r -> typed response_jsont (to_string r)
      | None ->
          raise
            (unexpected ~reason:"the stream ended before the response did" ""))

let responses () =
  responses_with A.Responses.Response_stream_event.jsont
    A.Responses.Response.jsont ()

let beta_responses () =
  responses_with A.Responses.Beta_response_stream_event.jsont
    A.Responses.Beta_response.jsont ()

(* Speech, transcriptions and images: their streams end with an event
   that has the result, or its last piece, and may then end with
   [data: [DONE]], as chat completions do. An [error] event, should one
   come, is an error. *)

let error_event data j =
  match str "type" j with
  | Some "error" ->
      raise (stream_error data (Option.value (present "error" j) ~default:j))
  | _ -> ()

let ended_before what =
  unexpected ~reason:("the stream ended before " ^ what) ""

let speech () =
  let audio = Buffer.create 65536 and finished = ref false in
  R.Stream.sse ~stop:"[DONE]" (fun (e : Openapi_runtime.Sse.event) ->
      let ev = typed A.Audio.Create_speech_response_stream_event.jsont e.data in
      (match ev.type_ with
      | Speech_audio_delta d -> (
          match Jsont.Json.decode Openapi_runtime.base64 (string d.audio) with
          | Ok b -> Buffer.add_string audio b
          | Error reason -> raise (unexpected ~reason e.data))
      | Speech_audio_done _ -> finished := true
      | Other j -> error_event e.data j);
      Some ev)
  |> R.Stream.map (fun _ ->
      if !finished then Buffer.contents audio
      else raise (ended_before "speech.audio.done"))

(* An object's members, but [type]. *)
let without_type = function
  | Jsont.Object (ms, m) ->
      Jsont.Object (List.filter (fun ((n, _), _) -> n <> "type") ms, m)
  | j -> j

let transcription () =
  let final = ref None in
  R.Stream.sse ~stop:"[DONE]" (fun (e : Openapi_runtime.Sse.event) ->
      let ev =
        typed A.Audio.Create_transcription_response_stream_event.jsont e.data
      in
      (match ev.type_ with
      | Transcript_text_done _ -> final := Some (without_type (parse e.data))
      | Other j -> error_event e.data j
      | Transcript_text_delta _ | Transcript_text_segment _ -> ());
      Some ev)
  |> R.Stream.map (fun _ ->
      match !final with
      | Some j ->
          A.Audio.Create_transcription_response
          .Create_transcription_response_json
            (typed A.Audio.Create_transcription_response_json.jsont
               (to_string j))
      | None -> raise (ended_before "transcript.text.done"))

(* The images of the completed events, as an [Images_response]: the
   settings and the time of the last one, and its usage when it is the
   only one. *)
let images_response completed =
  match List.rev completed with
  | [] -> None
  | last :: _ as l ->
      let get k =
        match present k last with Some v -> [ (k, v) ] | None -> []
      in
      let image j =
        obj
          (match present "b64_json" j with
          | Some v -> [ ("b64_json", v) ]
          | None -> [])
      in
      Some
        (obj
           ((match present "created_at" last with
              | Some v -> [ ("created", v) ]
              | None -> [])
           @ [ ("data", arr (List.rev_map image l)) ]
           @ get "background" @ get "output_format" @ get "quality" @ get "size"
           @ get "model" @ get "safety_identifier"
           @ if List.length l = 1 then get "usage" else []))

let images_with event_jsont ~kind ~completed () =
  let images = ref [] in
  R.Stream.sse ~stop:"[DONE]" (fun (e : Openapi_runtime.Sse.event) ->
      let ev = typed event_jsont e.data in
      (match kind ev with
      | `Completed -> images := parse e.data :: !images
      | `Other j -> error_event e.data j
      | `Partial -> ());
      Some ev)
  |> R.Stream.map (fun _ ->
      match images_response (List.rev !images) with
      | Some j -> typed A.Images.Images_response.jsont (to_string j)
      | None -> raise (ended_before completed))

let images () =
  images_with A.Images.Image_gen_stream_event.jsont
    ~completed:"image_generation.completed"
    ~kind:(fun (ev : A.Images.Image_gen_stream_event.t) ->
      match ev.type_ with
      | Image_generation_completed _ -> `Completed
      | Image_generation_partial_image _ -> `Partial
      | Other j -> `Other j)
    ()

let image_edits () =
  images_with A.Images.Image_edit_stream_event.jsont
    ~completed:"image_edit.completed"
    ~kind:(fun (ev : A.Images.Image_edit_stream_event.t) ->
      match ev.type_ with
      | Image_edit_completed _ -> `Completed
      | Image_edit_partial_image _ -> `Partial
      | Other j -> `Other j)
    ()

(* Agents sessions: a session streams its events until it stops working,
   with an event that holds it whole. An [error] event may tell of a turn
   that failed, after which the session goes on: it is an error only if
   the stream ends before the session stops. *)

let session_end (ev : A.Agents.Session_event.t) =
  match ev.type_ with
  | Agent_session_idle e -> Some e.session
  | Agent_session_requires_action e -> Some e.session
  | Agent_session_budget_reached e -> Some e.session
  | Agent_session_failed e -> Some e.session
  | _ -> None

let agent_session () =
  let ended = ref None and error = ref None in
  R.Stream.sse ~stop:"[DONE]" (fun (e : Openapi_runtime.Sse.event) ->
      match !ended with
      | Some _ -> None
      | None ->
          let ev = typed A.Agents.Session_event.jsont e.data in
          (match ev.type_ with Error _ -> error := Some e.data | _ -> ());
          ended := session_end ev;
          Some ev)
  |> R.Stream.map (fun _ ->
      match (!ended, !error) with
      | Some session, _ -> session
      | None, Some data ->
          let j = parse data in
          raise
            (stream_error data (Option.value (present "error" j) ~default:j))
      | None, None ->
          raise
            (ended_before
               "the session stopped (agent.session.idle, requires_action, \
                budget_reached or failed)"))
