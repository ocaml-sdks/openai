include Openapi_async.Make (Openai_api.Api)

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
