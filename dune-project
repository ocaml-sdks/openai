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
 (name openai-api-async)
 (synopsis "Run the OpenAI API's operations with Async")
 (description "openapi-async (libcurl) with the OpenAI API's base URL, key, retry rules and timeout, and streamed chat completions and responses.")
 (tags (openai async))
 (depends (ocaml (>= 5.1)) dune (openai-api (= :version)) (openapi-runtime (>= 0.1.0)) (openapi-async (>= 0.1.0)) (async_kernel (>= v0.16))))
