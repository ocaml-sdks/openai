(** Send the OpenAI API's operations with Lwt.

    This is the runner of [Openapi_lwt], made for the OpenAI API
    ({!Openai_api.Api}): its functions return Lwt promises, and
    [Openapi_lwt.S] documents them. The API's settings come with it: the
    base URL [https://api.openai.com/v1], retries as OpenAI's own SDKs
    make them, and a timeout of 10 minutes for each attempt, since a
    response can take that long. {!Client.from_env} reads a key in
    [OPENAI_API_KEY] and a base URL in [OPENAI_BASE_URL], and
    [OPENAI_LOG=debug] logs every request on stderr.
    The program links one backend: [openapi-lwt-curl] or
    [openapi-lwt-cohttp] natively, or [openapi-lwt-js], which uses
    [fetch], when compiled with js_of_ocaml or wasm_of_ocaml. *)

include Openapi_lwt.S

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
    (Openai_api.Chat.Create_chat_completion_stream_response.t -> unit Lwt.t) ->
  Client.t ->
  Openai_api.Chat.Create_chat_completion_response.t Openapi_runtime.op ->
  Openai_api.Chat.Create_chat_completion_response.t Lwt.t
(** [chat_stream client op] sends [op], from [Chat.create_completion]
    with [stream] set to [true] in its body, and is the chat completion
    that its chunks make. [on_chunk] gets each chunk as it comes, with the
    next pieces of text, and the promise waits for it before reading on.

    The request is retried as {!val-run}'s until the response starts,
    but not once chunks have come. The promise fails with {!Error} if the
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
  ?on_event:(Openai_api.Responses.Response_stream_event.t -> unit Lwt.t) ->
  Client.t ->
  Openai_api.Responses.Response.t Openapi_runtime.op ->
  Openai_api.Responses.Response.t Lwt.t
(** [responses_stream client op] sends [op], from [Responses.create] with
    [stream] set to [true] in its body, and is the response that ends its
    events ([response.completed], or [response.incomplete]). [on_event]
    gets each event as it comes, such as [response.output_text.delta], and
    the promise waits for it before reading on.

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
  ?on_event:(Openai_api.Responses.Beta_response_stream_event.t -> unit Lwt.t) ->
  Client.t ->
  Openai_api.Responses.Beta_response.t Openapi_runtime.op ->
  Openai_api.Responses.Beta_response.t Lwt.t
(** [beta_responses_stream client op] is {!responses_stream} for
    [Responses.beta_create]. *)
