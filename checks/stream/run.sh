#!/bin/sh
# checks/stream/run.sh [PORT]: streamed chat completions, responses,
# speech, transcriptions, images and agent sessions, and uploads in
# parts, through the
# Lwt (libcurl), Eio and Async runners, against server.py, a local
# stand-in for the API.
# Each runner's output must be expected.txt.
set -eu
cd "$(dirname "$0")/../.."
PORT=${1:-8788}
dune build ./checks/stream/check_lwt.exe ./checks/stream/check_eio.exe ./checks/stream/check_async.exe
TMP=$(mktemp -d)
python3 checks/stream/server.py "$PORT" > "$TMP/server.log" 2>&1 &
SERVER=$!
trap 'kill $SERVER 2>/dev/null || true; rm -rf "$TMP"' EXIT INT TERM
sleep 1
export OPENAI_BASE_URL="http://127.0.0.1:$PORT/v1" OPENAI_API_KEY=test
for v in lwt eio async; do
  echo "== $v"
  ./_build/default/checks/stream/check_$v.exe > "$TMP/$v.txt"
  cat "$TMP/$v.txt"
  diff checks/stream/expected.txt "$TMP/$v.txt"
done
echo "expected output: lwt eio async"
