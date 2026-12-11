(** Streamed responses.

    A chat completion or a response created with [stream: true] comes as
    server-sent events. A chat completion comes as chunks, each with the
    next pieces of each choice's message, ended by [data: [DONE]]. A
    response comes as typed events, such as [response.output_text.delta],
    ended by [response.completed], whose [response] is the whole response.

    These decoders give the chunks or events, typed, and the chat
    completion or response that they make, as one created without
    [stream] would be. The runners' [chat_stream] and [responses_stream]
    use them: most programs need nothing else. They have no I/O, so that
    a program that reads the body itself can use them too: feed them its
    chunks as they come ([Openapi_runner.Stream]). *)

val chat :
  unit ->
  ( Openai_api.Chat.Create_chat_completion_stream_response.t,
    Openai_api.Chat.Create_chat_completion_response.t )
  Openapi_runner.Stream.t
(** A decoder for [Chat.create_completion]: each chunk, and the chat
    completion they make. Each choice's message gets its pieces of
    content and refusal in order, and its tool calls their pieces of
    arguments, by index; the usage comes from the chunk that has it
    ([stream_options: {include_usage: true}]).

    It raises [Openapi_runner.Error] as a [Status] error, with the HTTP
    status of the response, 200, when the stream reports an error; as an
    [Unexpected] error when a chunk is not what the specification
    describes, or when the body ends before [[DONE]]. *)

val responses :
  unit ->
  ( Openai_api.Responses.Response_stream_event.t,
    Openai_api.Responses.Response.t )
  Openapi_runner.Stream.t
(** A decoder for [Responses.create]: each event, and the response of the
    event that ends the stream, [response.completed] or
    [response.incomplete] (whose [status] and [incomplete_details] say
    why it stopped).

    It raises [Openapi_runner.Error] as a [Status] error when the stream
    reports an error: an [error] event, or [response.failed], with the
    response's error. It raises it as an [Unexpected] error when an event
    is not what the specification describes, or when the body ends
    before the response does. *)

val beta_responses :
  unit ->
  ( Openai_api.Responses.Beta_response_stream_event.t,
    Openai_api.Responses.Beta_response.t )
  Openapi_runner.Stream.t
(** {!responses} for [Responses.beta_create]. *)
