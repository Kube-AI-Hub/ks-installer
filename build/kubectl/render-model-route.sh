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
# Written to `$DSH_HOME/cordis.patch.yml`, the machine-level patch layer, which
# outranks the per-profile patch: the Models page must not be able to replace the
# endpoint the operator configured.
#
# Called by the entrypoint before the harness starts. Prints the route it
# installed so a misconfiguration is visible in the pod log rather than as an
# empty model picker.
set -euo pipefail

home="${DSH_HOME:-/var/lib/dsh}"
provider="${ASSISTANT_MODEL_PROVIDER:-platform}"
model="${ASSISTANT_MODEL_ID:-admin/Qwen3.5-0.8B}"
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

mkdir -p "$home"
patch="$home/cordis.patch.yml"

case "$provider" in
  platform)
    base_url="${base_url:-http://csghub-gateway.csghub.svc:8094/v1}"
    # The route goes into the adapter's own `providers` dictionary rather than a
    # separate provider row: the published package exports only `.`, so
    # `@deepseek-ai/dsh-llm-pi-ai/provider` resolves to nothing at runtime
    # (measured on 0.2.2-rc.5). A dictionary entry replaces the whole dictionary
    # of the layers before it, which is exactly the intent here — this deployment
    # offers one route.
    cat > "$patch" <<YAML
# Rendered by the kubectl tool image. Do not edit in place: it is rewritten on
# every start from the assistant-model Secret.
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
# Select the route for new sessions. The base composition defaults to the
# built-in deepseek-official route, which has no key here, so without this the
# reader would face an unroutable default and pick a model by hand every time.
- id: agent-default-model
  config:
    provider: platform
    model: ${model}
YAML
    ;;
  deepseek)
    # The built-in route reads these two names; setting them is the whole
    # configuration, and a provider row would only shadow it.
    base_url="${base_url:-https://api.deepseek.com/anthropic}"
    cat > "$patch" <<YAML
# Rendered by the kubectl tool image. The harness's built-in DeepSeek route
# serves an Anthropic-compatible endpoint, so only the credential reference and
# the endpoint are set here.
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
    ;;
  *)
    echo "assistant-model: unknown ASSISTANT_MODEL_PROVIDER=${provider}" >&2
    echo "assistant-model: expected 'platform' or 'deepseek'; the harness starts with no route" >&2
    rm -f "$patch"
    exit 0
    ;;
esac

echo "assistant-model: provider=${provider} model=${model} base=${base_url} key=\$${key_env}"
