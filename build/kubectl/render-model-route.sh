#!/bin/bash
#
# Render the assistant's model route from the environment.
#
# The harness needs a different shape depending on who serves the model, and the
# difference is not just a URL:
#
#   platform  the platform's AI gateway is OpenAI-compatible. The harness's own
#             DeepSeek route speaks Anthropic `/messages`, which the gateway does
#             not serve, so the route has to go through `llm-pi-ai` with an
#             explicit `api: openai-completions`.
#
#   deepseek  DeepSeek's own API *is* Anthropic-compatible, so the harness's
#             built-in route serves it and no provider row is needed — only the
#             key and the base URL.
#
# **Written to the profile layer, not the home layer.**
#
# The first version wrote `$DSH_HOME/cordis.patch.yml` (machine level), which
# outranks the profile patch. That made the Models page refuse to save anything
# touching the same row — it validates its write against the composed result and
# finds the home layer still winning:
#
#   Configuration for "llm-pi-ai" is overridden by a home patch or command-line overlay
#
# The intent was to keep a reader from replacing the deployment's endpoint, but
# the cost was that the product's own model configuration page did not work.
# A deployment that cannot be configured through its UI is the worse bug.
#
# So the deployment now writes the profile patch the page also writes, and sets
# only what it must: the default model and — for the platform gateway — the one
# provider route, keyed by a name of its own so a reader's own routes coexist.
#
# Called by the entrypoint before the harness starts. Prints the route it
# installed so a misconfiguration is visible in the pod log rather than as an
# empty model picker.
set -euo pipefail

home="${DSH_HOME:-/var/lib/dsh}"
profile="${ASSISTANT_PROFILE:-web}"
provider="${ASSISTANT_MODEL_PROVIDER:-platform}"
model="${ASSISTANT_MODEL_ID:-deepseek-v4.1-flash}"
base_url="${ASSISTANT_MODEL_BASE_URL:-}"
key_env="${ASSISTANT_MODEL_KEY_ENV:-}"

# Each provider has its own conventional key name; naming the wrong one makes
# the route load with no credential and fail at the first request instead of at
# startup.
if [ -z "$key_env" ]; then
  case "$provider" in
    deepseek) key_env="DEEPSEEK_API_KEY" ;;
    *) key_env="PLATFORM_MODEL_API_KEY" ;;
  esac
fi

dir="$home/profiles/$profile"
mkdir -p "$dir"
patch="$dir/cordis.patch.yml"

# The profile patch also holds rows the Models page wrote (theme, welcome
# notice). Overwriting the file would discard them, so the deployment's rows are
# marked and replaced in place while everything else is preserved.
marker="# assistant-model: rendered from the assistant-model Secret"

if [ -f "$patch" ] && grep -qF "$marker" "$patch"; then
  # Drop the previous deployment block, keep the reader's rows.
  #
  # The block starts at the marker line and ends at the last of the ids this
  # script owns — not at the next `- id:` — because the block contains two rows
  # and a naive "stop at the next id" leaves the second one behind, so a restart
  # appended a duplicate. Measured: two renders produced two `llm-pi-ai` rows.
  awk -v m="$marker" '
    $0 == m { skip = 1; next }
    skip {
      if ($0 ~ /^- id: (llm-pi-ai|llm-deepseek|agent-default-model)$/) next
      if ($0 ~ /^- id: /) skip = 0
      else next
    }
    { print }
  ' "$patch" > "$patch.tmp"
  mv "$patch.tmp" "$patch"
fi

render_platform() {
  base_url="${base_url:-http://csghub-aigateway.csghub.svc:8094/v1}"
  cat >> "$patch" <<YAML

${marker}
# Rewritten on every start; edit the assistant-model Secret instead.
- id: llm-pi-ai
  config:
    providers:
      platform:
        displayName: 算力管理平台
        api: openai-completions
        baseURL: ${base_url}
        apiKeyEnv: ${key_env}
        models:
          - id: ${model}
            name: ${model}
            contextWindow: ${ASSISTANT_MODEL_CONTEXT_WINDOW:-32768}
- id: agent-default-model
  config:
    provider: platform
    model: ${model}
YAML
}

render_deepseek() {
  base_url="${base_url:-https://api.deepseek.com/anthropic}"
  cat >> "$patch" <<YAML

${marker}
# Rewritten on every start; edit the assistant-model Secret instead.
- id: llm-deepseek
  config:
    apiKeyEnv: ${key_env}
    baseURL: ${base_url}
    models:
      - id: ${model}
- id: agent-default-model
  config:
    provider: deepseek-official
    model: ${model}
YAML
}

case "$provider" in
  platform) render_platform ;;
  deepseek) render_deepseek ;;
  *)
    echo "assistant-model: unknown ASSISTANT_MODEL_PROVIDER=${provider}" >&2
    echo "assistant-model: expected 'platform' or 'deepseek'; the harness starts with no route" >&2
    exit 0
    ;;
esac

# The home layer must not shadow the same rows, or the Models page will refuse to
# save them (see the header). Clear only the rows this script used to own there.
#
# Unconditional, not marker-gated: an image built before this fix wrote the home
# patch without any marker, and a marker check would leave exactly the rows that
# block the page — the state a reader upgrading from that image is in.
home_patch="$home/cordis.patch.yml"
if [ -f "$home_patch" ] && grep -qE '^- id: (llm-pi-ai|llm-deepseek|agent-default-model)$' "$home_patch"; then
  awk '
    /^- id: / { drop = ($0 ~ /^- id: (llm-pi-ai|llm-deepseek|agent-default-model)$/) }
    !drop { print }
  ' "$home_patch" > "$home_patch.tmp"
  # A file left with only blank lines and comments carries no rows; removing it
  # keeps `composeEntries` from seeing an empty layer at all.
  if grep -qE '^- id:' "$home_patch.tmp"; then
    mv "$home_patch.tmp" "$home_patch"
  else
    rm -f "$home_patch.tmp" "$home_patch"
  fi
  echo "assistant-model: removed stale rows from the home patch so the Models page can edit them"
fi

echo "assistant-model: provider=${provider} model=${model} base=${base_url} key=\$${key_env} -> profiles/${profile}/cordis.patch.yml"
