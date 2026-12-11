(** Streamed answers.

    A chat completion or a response created with [stream: true] comes as
    server-sent events. A chat completion comes as chunks, each with the
    next pieces of each choice's message, ended by [data: [DONE]]. A
    response comes as typed events, such as [response.output_text.delta],
    ended by [response.completed], whose [response] is the whole response.

    Speech, transcriptions and images stream as typed events too, ended
    by one that holds the result or its last piece.

    These decoders give the chunks or events, typed, and what they make,
    as a request without streaming would get it. The runners'
    [chat_stream], [responses_stream], [speech_stream],
    [transcription_stream], [image_stream] and [image_edit_stream] use
    them: most programs need nothing else. They have no I/O, so that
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

(** {1 Speech, transcriptions and images}

    These streams end with an event that holds the result, or its last
    piece, which a [data: [DONE]] may follow. Each decoder raises [Openapi_runner.Error] as a [Status] error
    when the stream reports an error in an [error] event; as an
    [Unexpected] error when an event is not what the specification
    describes, or when the body ends before the event that ends the
    stream. *)

val speech :
  unit ->
  ( Openai_api.Audio.Create_speech_response_stream_event.t,
    string )
  Openapi_runner.Stream.t
(** A decoder for [Audio.create_speech] with [stream_format] set to
    [sse]: each event, and the audio, the bytes of its
    [speech.audio.delta] events decoded from base64 and put together.
    The usage is in the [speech.audio.done] event. *)

val transcription :
  unit ->
  ( Openai_api.Audio.Create_transcription_response_stream_event.t,
    Openai_api.Audio.Create_transcription_response.t )
  Openapi_runner.Stream.t
(** A decoder for [Audio.create_transcription] with [stream] set to
    [true]: each event, and the transcription of the
    [transcript.text.done] event that ends the stream, as a
    [Create_transcription_response_json]: its text, and its languages,
    log probabilities and usage when they are there. The segments of a
    diarized transcription come as [transcript.text.segment] events
    only. *)

val images :
  unit ->
  ( Openai_api.Images.Image_gen_stream_event.t,
    Openai_api.Images.Images_response.t )
  Openapi_runner.Stream.t
(** A decoder for [Images.create] with [stream] set to [true]: each event,
    the partial images included, and the response that the
    [image_generation.completed] events make: their images, in order,
    with the settings and creation time of the last one. The usage is
    there when a single image was completed; otherwise, each completed
    event has its own. *)

val image_edits :
  unit ->
  ( Openai_api.Images.Image_edit_stream_event.t,
    Openai_api.Images.Images_response.t )
  Openapi_runner.Stream.t
(** {!images} for [Images.create_edit] and [Images.create_edit_multipart],
    whose events are [image_edit.partial_image] and
    [image_edit.completed]. *)
