#!/bin/sh
# gen/update-spec.sh [REV]: update gen/spec/openai.json to the
# specification that OpenAI publishes (openapi.json in
# openai/openai-openapi) at REV, a commit, by default the latest on
# main; regenerate the bindings
# (gen/gen-api.sh), and print what changed in their interfaces
# (openapi-gen-diff, from openapi-gen: modules, values and types removed
# or added). Review the changes with git diff, then commit gen/spec,
# api/ and webhooks/ together.
#
# It asks api.github.com for the commit, with $GH_TOKEN if it is set.
set -eu
cd "$(dirname "$0")/.."
REV=${1:-main}
REPO=$(awk '$1 == "spec" { print $2 }' gen/spec/VERSION)
SPEC_PATH=$(awk '$1 == "spec" { print $4 }' gen/spec/VERSION)
[ -n "$REPO" ] && [ -n "$SPEC_PATH" ] || { echo "gen/spec/VERSION: no spec line" >&2; exit 1; }

api() {
  if [ -n "${GH_TOKEN:-}" ]; then
    curl -sfL -H "Authorization: Bearer $GH_TOKEN" "https://api.github.com/$1"
  else
    curl -sfL "https://api.github.com/$1"
  fi
}

info=$(api "repos/$REPO/commits/$REV") || { echo "cannot find $REPO@$REV" >&2; exit 1; }
SHA=$(printf '%s' "$info" | sed -n 's/^  "sha": "\([0-9a-f]*\)".*/\1/p' | head -1)
DATE=$(printf '%s' "$info" | sed -n 's/.*"date": "\([0-9-]*\)T.*/\1/p' | head -1)
[ -n "$SHA" ] || { echo "cannot read the commit of $REPO@$REV" >&2; exit 1; }
OLD_SHA=$(awk '$1 == "spec" { print substr($3, 1, 7) }' gen/spec/VERSION)
echo "spec: $REPO@$OLD_SHA -> @$(printf '%.7s' "$SHA") ($DATE), $SPEC_PATH"

OLD=$(mktemp -d)
trap 'rm -rf "$OLD" gen/spec/openai.json.new' EXIT INT TERM
curl -sfL "https://raw.githubusercontent.com/$REPO/$SHA/$SPEC_PATH" > gen/spec/openai.json.new ||
  { echo "cannot download $SPEC_PATH at $REPO@$SHA" >&2; exit 1; }
if cmp -s gen/spec/openai.json.new gen/spec/openai.json; then
  echo "The specification has not changed."
else
  cp -r api "$OLD"
  mv gen/spec/openai.json.new gen/spec/openai.json
  echo "spec $REPO $SHA $SPEC_PATH" > gen/spec/VERSION
  ./gen/gen-api.sh
  # openapi-gen-diff: from a checkout linked as openapi-gen (see
  # README.md), or else installed.
  if [ -d openapi-gen/gen/diff ]; then
    dune build ./openapi-gen/gen/diff/openapi_gen_diff.exe
    DIFF=./_build/default/openapi-gen/gen/diff/openapi_gen_diff.exe
  else
    DIFF=openapi-gen-diff
  fi
  "$DIFF" -name API "$OLD/api" api
fi
