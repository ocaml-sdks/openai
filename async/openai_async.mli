(** Send the OpenAI API's operations with Async.

    This is the runner of [Openapi_async], made for the OpenAI API
    ({!Openai_api.Api}): its functions return Async deferreds, and
    [Openapi_async.S] documents them. The API's settings come with it: the
    base URL [https://api.openai.com/v1], retries as OpenAI's own SDKs
    make them, and a timeout of 10 minutes for each attempt, since a
    response can take that long. {!Client.from_env} reads a key in
    [OPENAI_API_KEY] and a base URL in [OPENAI_BASE_URL], and
    [OPENAI_LOG=debug] logs every request on stderr.
    [openapi-async] uses libcurl. *)

open Async_kernel
include Openapi_async.S

(** {1 Streamed responses} *)

val chat_stream :
  ?timeout:float ->
  ?retry:retry ->
  ?idempotent:bool ->
  ?follow_redirects:bool ->
  ?headers:(string * string) list ->
  ?on_response:(status:int -> headers:(string * string) list -> unit) ->
  ?on_retry:(attempt:int -> delay:float -> Openapi_runner.error -> unit) ->
  ?credentials:bool ->
  ?deadline:float ->
  ?on_chunk:
    (Openai_api.Chat.Create_chat_completion_stream_response.t ->
    unit Deferred.t) ->
  Client.t ->
  Openai_api.Chat.Create_chat_completion_response.t Openapi_runtime.op ->
  Openai_api.Chat.Create_chat_completion_response.t Deferred.t
(** [chat_stream client op] sends [op], from [Chat.create_completion]
    with [stream] set to [true] in its body, and is the chat completion
    that its chunks make. [on_chunk] gets each chunk as it comes, with the
    next pieces of text, and the deferred it returns is waited for before reading on.

    The request is retried as {!val-run}'s until the response starts,
    but not once chunks have come. The deferred fails with {!Error} if the
    stream reports an error, or if it ends before [[DONE]]
    ({!Openai_stream.chat}). [timeout] applies to each wait for the next
    piece of the body, so that a long answer can take as long as it needs
    while it keeps coming. [deadline] limits the whole call, in seconds:
    once it passes, the connection is closed and the call fails with
    [Openapi_runner.Deadline]. There is none by default.

    Without [stream] in its body, the answer is the whole chat completion
    at once: [chat_stream] gives it too, without chunks. *)

val responses_stream :
  ?timeout:float ->
  ?retry:retry ->
  ?idempotent:bool ->
  ?follow_redirects:bool ->
  ?headers:(string * string) list ->
  ?on_response:(status:int -> headers:(string * string) list -> unit) ->
  ?on_retry:(attempt:int -> delay:float -> Openapi_runner.error -> unit) ->
  ?credentials:bool ->
  ?deadline:float ->
  ?on_event:(Openai_api.Responses.Response_stream_event.t -> unit Deferred.t) ->
  Client.t ->
  Openai_api.Responses.Response.t Openapi_runtime.op ->
  Openai_api.Responses.Response.t Deferred.t
(** [responses_stream client op] sends [op], from [Responses.create] with
    [stream] set to [true] in its body, and is the response that ends its
    events ([response.completed], or [response.incomplete]). [on_event]
    gets each event as it comes, such as [response.output_text.delta], and
    the deferred it returns is waited for before reading on.

    It is retried, times out and fails as {!chat_stream}: with {!Error}
    when the stream reports an error, including [response.failed]
    ({!Openai_stream.responses}). Without [stream] in its body, the
    answer is the whole response at once: [responses_stream] gives it
    too, without events. *)

val beta_responses_stream :
  ?timeout:float ->
  ?retry:retry ->
  ?idempotent:bool ->
  ?follow_redirects:bool ->
  ?headers:(string * string) list ->
  ?on_response:(status:int -> headers:(string * string) list -> unit) ->
  ?on_retry:(attempt:int -> delay:float -> Openapi_runner.error -> unit) ->
  ?credentials:bool ->
  ?deadline:float ->
  ?on_event:
    (Openai_api.Responses.Beta_response_stream_event.t -> unit Deferred.t) ->
  Client.t ->
  Openai_api.Responses.Beta_response.t Openapi_runtime.op ->
  Openai_api.Responses.Beta_response.t Deferred.t
(** [beta_responses_stream client op] is {!responses_stream} for
    [Responses.beta_create]. *)

val speech_stream :
  ?timeout:float ->
  ?retry:retry ->
  ?idempotent:bool ->
  ?follow_redirects:bool ->
  ?headers:(string * string) list ->
  ?on_response:(status:int -> headers:(string * string) list -> unit) ->
  ?on_retry:(attempt:int -> delay:float -> Openapi_runner.error -> unit) ->
  ?credentials:bool ->
  ?deadline:float ->
  ?on_event:
    (Openai_api.Audio.Create_speech_response_stream_event.t -> unit Deferred.t) ->
  Client.t ->
  string Openapi_runtime.op ->
  string Deferred.t
(** [speech_stream client op] sends [op], from [Audio.create_speech] with
    [stream_format] set to [sse] in its body, and is the audio that its
    [speech.audio.delta] events make ({!Openai_stream.speech}). [on_event]
    gets each event as it comes; the usage is in [speech.audio.done].
    It is retried, times out and fails as {!chat_stream}. Without
    [stream_format] set to [sse], the audio comes as it is:
    [speech_stream] gives it too, without events. *)

val transcription_stream :
  ?timeout:float ->
  ?retry:retry ->
  ?idempotent:bool ->
  ?follow_redirects:bool ->
  ?headers:(string * string) list ->
  ?on_response:(status:int -> headers:(string * string) list -> unit) ->
  ?on_retry:(attempt:int -> delay:float -> Openapi_runner.error -> unit) ->
  ?credentials:bool ->
  ?deadline:float ->
  ?on_event:
    (Openai_api.Audio.Create_transcription_response_stream_event.t ->
    unit Deferred.t) ->
  Client.t ->
  Openai_api.Audio.Create_transcription_response.t Openapi_runtime.op ->
  Openai_api.Audio.Create_transcription_response.t Deferred.t
(** [transcription_stream client op] sends [op], from
    [Audio.create_transcription] with [stream] set to [true] in its body,
    and is the transcription of its [transcript.text.done] event
    ({!Openai_stream.transcription}). [on_event] gets each event as it
    comes, such as [transcript.text.delta]. It is retried, times out and
    fails as {!chat_stream}. Without [stream], the answer is the whole
    transcription at once: [transcription_stream] gives it too, without
    events. *)

val image_stream :
  ?timeout:float ->
  ?retry:retry ->
  ?idempotent:bool ->
  ?follow_redirects:bool ->
  ?headers:(string * string) list ->
  ?on_response:(status:int -> headers:(string * string) list -> unit) ->
  ?on_retry:(attempt:int -> delay:float -> Openapi_runner.error -> unit) ->
  ?credentials:bool ->
  ?deadline:float ->
  ?on_event:(Openai_api.Images.Image_gen_stream_event.t -> unit Deferred.t) ->
  Client.t ->
  Openai_api.Images.Images_response.t Openapi_runtime.op ->
  Openai_api.Images.Images_response.t Deferred.t
(** [image_stream client op] sends [op], from [Images.create] with
    [stream] set to [true] in its body, and is the response that its
    [image_generation.completed] events make ({!Openai_stream.images}).
    [on_event] gets each event as it comes, the partial images included.
    It is retried, times out and fails as {!chat_stream}. Without
    [stream], the answer is the whole response at once: [image_stream]
    gives it too, without events. *)

val image_edit_stream :
  ?timeout:float ->
  ?retry:retry ->
  ?idempotent:bool ->
  ?follow_redirects:bool ->
  ?headers:(string * string) list ->
  ?on_response:(status:int -> headers:(string * string) list -> unit) ->
  ?on_retry:(attempt:int -> delay:float -> Openapi_runner.error -> unit) ->
  ?credentials:bool ->
  ?deadline:float ->
  ?on_event:(Openai_api.Images.Image_edit_stream_event.t -> unit Deferred.t) ->
  Client.t ->
  Openai_api.Images.Images_response.t Openapi_runtime.op ->
  Openai_api.Images.Images_response.t Deferred.t
(** [image_edit_stream client op] is {!image_stream} for
    [Images.create_edit] and [Images.create_edit_multipart], whose events
    are [image_edit.partial_image] and [image_edit.completed]
    ({!Openai_stream.image_edits}). *)

(** {1 Uploads in parts} *)

val agent_session_stream :
  ?timeout:float ->
  ?retry:retry ->
  ?idempotent:bool ->
  ?follow_redirects:bool ->
  ?headers:(string * string) list ->
  ?on_response:(status:int -> headers:(string * string) list -> unit) ->
  ?on_retry:(attempt:int -> delay:float -> Openapi_runner.error -> unit) ->
  ?credentials:bool ->
  ?deadline:float ->
  ?on_event:(Openai_api.Agents.Session_event.t -> unit Async_kernel.Deferred.t) ->
  Client.t ->
  Openai_api.Agents.Session_resource.t Openapi_runtime.op ->
  Openai_api.Agents.Session_resource.t Async_kernel.Deferred.t
(** [agent_session_stream client op] sends [op], from
    [Agents.create_session] with [stream] set to [true] in its body, and
    is the session once it stops working: idle, waiting for actions such
    as tool results, paused at its spending limit, or failed
    ({!Openai_stream.agent_session}). [on_event] gets each event as it
    comes, the one that says the session stopped included; the body is
    not read past it. It is retried, times out and fails as
    {!chat_stream}. Without [stream], the session comes as it is, without
    events. To follow the session's later runs, such as after sending it
    tool results, [stream_with] can read [Agents.list_session_events]
    with [Openapi_runner.Stream.sse_json Agents.Session_event.jsont], and
    {!Openai_stream.session_end} tells where each one ends. *)

val upload_in_parts :
  ?part_size:int ->
  ?md5:string ->
  Client.t ->
  Openai_api.Uploads.Create_upload_request.t ->
  (int -> string Deferred.t) ->
  Openai_api.Uploads.Upload.t Deferred.t
(** [upload_in_parts client request read] uploads a file of
    [request.bytes] bytes in parts, with the Uploads API: it creates the
    upload ([Uploads.create] with [request]), adds the parts one after the
    other, each of [part_size] bytes (64,000,000 by default, under
    OpenAI's limit of 64 MB) but the last, and completes the upload with
    their ids, in order, and [md5] if given. [read n] gives the next [n]
    bytes of the file: exactly [n], or the call fails with
    [Invalid_argument]. The result is the completed upload, whose [file]
    is the file to use elsewhere.

    Each request is retried as {!val-run}'s. When one fails, or [read]
    does, the upload is cancelled ([Uploads.cancel], whose own failure is
    ignored), and the call fails with the first error. The API counts
    every part it receives against [request.bytes]: a part sent again
    after a retry whose first attempt arrived is refused once the parts
    would exceed it ([uploaded_bytes_above_specified]), so such an upload
    fails, and is cancelled, rather than make a wrong file. A part holds
    [part_size] bytes in memory at a time.
    Raises [Invalid_argument] if [part_size] is less than 1. *)
