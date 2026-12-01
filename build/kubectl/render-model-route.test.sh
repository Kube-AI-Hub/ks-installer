#!/bin/sh
#
# The model route is rendered from the environment, so the branch that decides
# the shape is worth pinning: the two providers differ in protocol, not just in
# URL, and getting it wrong produces an empty model picker rather than an error.
#
# Runs on the build host (any POSIX shell), not in the image.
set -eu

SCRIPT="$(cd "$(dirname "$0")" && pwd)/render-model-route.sh"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

# platform: an OpenAI-compatible gateway goes through llm-pi-ai with an explicit
# protocol, because the harness's built-in route speaks Anthropic.
DSH_HOME="$TMP/p" ASSISTANT_MODEL_PROVIDER=platform \
  ASSISTANT_MODEL_ID=deepseek-v4.1-flash \
  ASSISTANT_MODEL_BASE_URL=http://gw.example/v1 \
  "$SCRIPT" >/dev/null
P="$TMP/p/profiles/web/cordis.patch.yml"
grep -q "id: llm-pi-ai" "$P" || fail "platform route does not target the pi-ai adapter"
grep -q "api: openai-completions" "$P" || fail "platform route does not declare the protocol"
grep -q "baseURL: http://gw.example/v1" "$P" || fail "platform route lost the endpoint"
grep -q "apiKeyEnv: PLATFORM_MODEL_API_KEY" "$P" || fail "platform route does not reference the key"

# deepseek: the built-in route is Anthropic-native, so no provider row is needed
# and adding one would shadow the adapter the bundle already mounted.
DSH_HOME="$TMP/d" ASSISTANT_MODEL_PROVIDER=deepseek ASSISTANT_MODEL_ID=deepseek-chat \
  "$SCRIPT" >/dev/null
D="$TMP/d/profiles/web/cordis.patch.yml"
grep -q "id: llm-deepseek" "$D" || fail "deepseek route does not target the built-in adapter"
grep -q "id: llm-pi-ai" "$D" && fail "deepseek route added a pi-ai row it does not need"
grep -q "apiKeyEnv: DEEPSEEK_API_KEY" "$D" || fail "deepseek route does not reference its key"

# An unknown provider must leave the harness without a route and say why, rather
# than writing a patch that fails at load time.
DSH_HOME="$TMP/x" ASSISTANT_MODEL_PROVIDER=bogus "$SCRIPT" >/dev/null 2>"$TMP/err"
test -f "$TMP/x/profiles/web/cordis.patch.yml" && fail "an unknown provider still wrote a patch"
grep -q "unknown ASSISTANT_MODEL_PROVIDER" "$TMP/err" || fail "an unknown provider did not explain itself"

# The deployment writes the **profile** layer, and must not shadow it from the
# home layer: the Models page validates its own write against the composed result
# and refuses when a home patch wins ("overridden by a home patch"). A previous
# version wrote the home layer, and that made the page unable to save anything
# touching `llm-pi-ai`.
DSH_HOME="$TMP/h" ASSISTANT_MODEL_PROVIDER=platform "$SCRIPT" >/dev/null
test -f "$TMP/h/cordis.patch.yml" && fail "the deployment must not write the home patch"

# Rows the reader's Models page wrote must survive, and repeated starts must not
# accumulate duplicates. Two renders used to leave two `llm-pi-ai` rows.
mkdir -p "$TMP/r/profiles/web"
printf '%s\n' '- id: ui-theme' '  config:' '    preference: system' > "$TMP/r/profiles/web/cordis.patch.yml"
for _ in 1 2 3; do DSH_HOME="$TMP/r" ASSISTANT_MODEL_PROVIDER=platform "$SCRIPT" >/dev/null; done
R="$TMP/r/profiles/web/cordis.patch.yml"
[ "$(grep -c '^- id: ui-theme' "$R")" = "1" ] || fail "a reader row was lost or duplicated"
[ "$(grep -c '^- id: llm-pi-ai' "$R")" = "1" ] || fail "the route row duplicated across restarts"

# A home patch left by an older image must be cleared, or the page stays blocked.
mkdir -p "$TMP/o/profiles/web"
printf '%s\n' '- id: llm-pi-ai' '  config:' '    providers: {}' > "$TMP/o/cordis.patch.yml"
printf '%s\n' '- id: ui-theme' '  config:' '    preference: system' > "$TMP/o/profiles/web/cordis.patch.yml"
DSH_HOME="$TMP/o" ASSISTANT_MODEL_PROVIDER=platform "$SCRIPT" >/dev/null
grep -q '^- id: llm-pi-ai' "$TMP/o/cordis.patch.yml" && fail "a stale home row still shadows the page"
grep -q '^- id: ui-theme' "$TMP/o/profiles/web/cordis.patch.yml" || fail "clearing the home row removed the profile row"

echo "render-model-route: all cases pass"
