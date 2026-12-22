(lang dune 3.18)
(name openai-api)
(generate_opam_files true)
(license ISC)
(authors "Jérôme Vouillon")
(maintainers "Jérôme Vouillon <jerome.vouillon@gmail.com>")
(source (github ocaml-sdks/openai))
(documentation https://ocaml-sdks.github.io/openai/)
(maintenance_intent "(latest)")

(package
 (name openai-api)
 (synopsis "Bindings for the whole OpenAI API, generated from OpenAI's OpenAPI specification")
 (description "All of the OpenAI API's operations, one module per group (Openai_api.Responses, Openai_api.Chat, Openai_api.Files, Openai_api.Models, ...), with a type and a jsont codec for each schema. An operation describes a request and decodes its response, without I/O: run it with openai-api-lwt, openai-api-eio or openai-api-async. openai-api.stream rebuilds a chat completion or a response from the chunks or events of its stream.")
 (tags (openai llm openapi))
 (depends (ocaml (>= 4.14)) dune (openapi-runtime (>= 0.1.0)) (jsont (>= 0.4.0)) (bytesrw (>= 0.1.0)) (ptime (>= 1.2.0))))

(package
 (name openai-api-lwt)
 (synopsis "Run the OpenAI API's operations with Lwt, natively and in JavaScript")
 (description "openapi-lwt with the OpenAI API's base URL, key, retry rules and timeout, and streamed chat completions and responses. openapi-lwt is a dune virtual library: link one of openapi-lwt-curl, openapi-lwt-cohttp (native) or openapi-lwt-js (js_of_ocaml / wasm_of_ocaml).")
 (tags (openai lwt))
 (depends (ocaml (>= 4.14)) dune (openai-api (= :version)) (openapi-runtime (>= 0.1.0)) (openapi-lwt (>= 0.1.0)) (lwt (>= 5.7.0))))

(package
 (name openai-api-eio)
 (synopsis "Run the OpenAI API's operations with Eio")
 (description "openapi-eio (cohttp-eio, with TLS from tls-eio) with the OpenAI API's base URL, key, retry rules and timeout, and streamed chat completions and responses.")
 (tags (openai eio))
 (depends (ocaml (>= 5.1)) dune (openai-api (= :version)) (openapi-runtime (>= 0.1.0)) (openapi-eio (>= 0.1.0)) (eio (>= 1.0)) (cstruct (>= 6.0.1))))

(package
 (name openai-api-websocket-eio)
 (synopsis "The OpenAI Realtime and Live APIs, and responses, over WebSocket, with Eio")
 (description "A Realtime or Live session, or responses, over WebSocket with Eio: the events of openai-api.realtime, openai-api.live and openai-api.responses-ws, sent and received as WebSocket messages with the websocket library, over TLS from tls-eio, with the credentials and base URL of an openai-api-eio client.")
 (tags (openai eio realtime websocket))
 (depends (ocaml (>= 5.1)) dune (openai-api (= :version)) (openai-api-eio (= :version)) (openapi-runtime (>= 0.1.0)) (openapi-eio (>= 0.1.0)) (eio (>= 1.0)) (websocket (>= 2.18)) (cohttp (>= 6.0.0)) (cohttp-eio (>= 6.0.0)) (tls (>= 2.0.1)) (tls-eio (>= 2.0.1)) (x509 (>= 1.0.0)) (domain-name (>= 0.3.0)) (ca-certs (>= 1.0.1)) (mirage-crypto-rng (>= 2.0.1)) (base64 (>= 3.3.0)) (uri (>= 4.0.0)) (eio_main :with-test)))
(package
 (name openai-api-websocket-lwt)
 (synopsis "The OpenAI Realtime and Live APIs, and responses, over WebSocket, with Lwt on Unix")
 (description "A Realtime or Live session, or responses, over WebSocket with Lwt: the events of openai-api.realtime, openai-api.live and openai-api.responses-ws, sent and received as WebSocket messages with the websocket library, over TLS from tls-lwt, with the credentials and base URL of an openai-api-lwt client.")
 (tags (openai lwt realtime websocket))
 (depends (ocaml (>= 4.14)) dune (openai-api (= :version)) (openai-api-lwt (= :version)) (openapi-runtime (>= 0.1.0)) (openapi-lwt (>= 0.1.0)) (lwt (>= 5.7.0)) (websocket (>= 2.18)) (cohttp (>= 6.0.0)) (tls (>= 2.0.1)) (tls-lwt (>= 2.0.1)) (x509 (>= 1.0.0)) (domain-name (>= 0.3.0)) (ca-certs (>= 1.0.1)) (mirage-crypto-rng (>= 2.0.1)) (base64 (>= 3.3.0)) (uri (>= 4.0.0)) (openapi-lwt-curl :with-test)))
(package
 (name openai-api-websocket-js)
 (synopsis "The OpenAI Realtime API over the WebSocket of JavaScript")
 (description "A Realtime session for js_of_ocaml and wasm_of_ocaml, in browsers and node: the events of openai-api.realtime, sent and received with the environment's WebSocket, with the key of an openai-api-lwt client sent as a subprotocol. In a browser, the key is an ephemeral one.")
 (tags (openai js_of_ocaml wasm_of_ocaml realtime websocket))
 (depends (ocaml (>= 4.14)) dune (openai-api (= :version)) (openai-api-lwt (= :version)) (openapi-runtime (>= 0.1.0)) (openapi-lwt (>= 0.1.0)) (lwt (>= 5.7.0)) (js_of_ocaml (>= 6.0.0)) (js_of_ocaml-ppx (>= 6.0.0)) (openapi-lwt-js :with-test)))
(package
 (name openai-api-async)
 (synopsis "Run the OpenAI API's operations with Async")
 (description "openapi-async with the OpenAI API's base URL, key, retry rules and timeout, and streamed chat completions and responses. A program links openapi-async\'s backend too: openapi-async-curl, with libcurl.")
 (tags (openai async))
 (depends (ocaml (>= 5.1)) dune (openai-api (= :version)) (openapi-runtime (>= 0.1.0)) (openapi-async (>= 0.1.0)) (async_kernel (>= v0.16))))
