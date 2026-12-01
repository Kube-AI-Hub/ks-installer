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
  ASSISTANT_MODEL_ID=admin/Qwen3.5-0.8B \
  ASSISTANT_MODEL_BASE_URL=http://gw.example/v1 \
  "$SCRIPT" >/dev/null
grep -q "dsh-llm-pi-ai/provider" "$TMP/p/cordis.patch.yml" || fail "platform route is not a pi-ai provider row"
grep -q "api: openai-completions" "$TMP/p/cordis.patch.yml" || fail "platform route does not declare the protocol"
grep -q "baseURL: http://gw.example/v1" "$TMP/p/cordis.patch.yml" || fail "platform route lost the endpoint"
grep -q "apiKeyEnv: PLATFORM_MODEL_API_KEY" "$TMP/p/cordis.patch.yml" || fail "platform route does not reference the key"

# deepseek: the built-in route is Anthropic-native, so no provider row is needed
# and adding one would shadow the adapter the bundle already mounted.
DSH_HOME="$TMP/d" ASSISTANT_MODEL_PROVIDER=deepseek ASSISTANT_MODEL_ID=deepseek-chat \
  "$SCRIPT" >/dev/null
grep -q "id: llm-deepseek" "$TMP/d/cordis.patch.yml" || fail "deepseek route does not target the built-in adapter"
grep -q "dsh-llm-pi-ai/provider" "$TMP/d/cordis.patch.yml" && fail "deepseek route added a pi-ai row it does not need"
grep -q "apiKeyEnv: DEEPSEEK_API_KEY" "$TMP/d/cordis.patch.yml" || fail "deepseek route does not reference its key"

# An unknown provider must leave the harness without a route and say why, rather
# than writing a patch that fails at load time.
DSH_HOME="$TMP/x" ASSISTANT_MODEL_PROVIDER=bogus "$SCRIPT" >/dev/null 2>"$TMP/err"
test -f "$TMP/x/cordis.patch.yml" && fail "an unknown provider still wrote a patch"
grep -q "unknown ASSISTANT_MODEL_PROVIDER" "$TMP/err" || fail "an unknown provider did not explain itself"

echo "render-model-route: all cases pass"
