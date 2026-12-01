#!/bin/bash
#
# Container entrypoint for the kubectl tool Pod.
#
# Two roles, one container:
#
# - `assistant` (set by the console when the AI dock is enabled): start the
#   DeepSeek Harness web UI next to the shell, then keep the container alive the
#   same way the plain mode does. The console reverse-proxies the harness under
#   `/kube-frontend/assistant/<user>/`; the harness itself serves origin-root
#   routes, so the proxy strips that prefix.
# - anything else (no argument): stay alive so the console can `exec` a shell
#   into this container. This is the pre-assistant behaviour and must not change.
#
# The harness is optional on purpose. A missing model credential, a missing
# binary or a failed start must never take the kubectl terminal away: the
# terminal is the older, always-available capability.
set -euo pipefail

HARNESS_PORT="${ASSISTANT_PORT:-3080}"
HARNESS_HOME="${DSH_HOME:-/var/lib/dsh}"
HARNESS_LOG="${HARNESS_HOME}/harness.log"
TOKEN_FILE="${HARNESS_HOME}/.console-launch-token"

log() { echo "assistant: $*" >&2; }

# The browser-visible authority. The harness fences every /api request on it,
# so it has to be the host the console is served from, not the pod address.
console_host() {
  if [ -n "${ASSISTANT_PUBLIC_URL:-}" ]; then
    printf '%s' "${ASSISTANT_PUBLIC_URL}" | sed -E 's#^https?://##; s#/.*$##'
  fi
}

# `--host` accepts one concrete address only; a wildcard is rejected. The pod IP
# is the interface the console reaches, and it is stable for the pod's lifetime.
pod_ip() {
  if [ -n "${POD_IP:-}" ]; then
    printf '%s' "${POD_IP}"
    return
  fi
  # The downward API is the supported source; this fallback keeps the image
  # runnable with `docker run` during development.
  hostname -i 2>/dev/null | awk '{print $1}'
}

start_harness() {
  mkdir -p "${HARNESS_HOME}"
  chmod 700 "${HARNESS_HOME}"

  local ip host
  ip="$(pod_ip)"
  host="$(console_host)"

  if [ -z "${ip}" ]; then
    log "no pod IP; the harness stays off (kubectl terminal is unaffected)"
    return 0
  fi
  if [ -z "${host}" ]; then
    log "ASSISTANT_PUBLIC_URL is unset; the harness stays off (kubectl terminal is unaffected)"
    return 0
  fi
  if ! command -v dsh >/dev/null 2>&1; then
    log "dsh is not installed; the harness stays off (kubectl terminal is unaffected)"
    return 0
  fi

  # A missing credential is a configuration gap, not a crash: the UI still
  # loads and says so, which is more useful than an absent tab.
  local key_env="${ASSISTANT_MODEL_KEY_ENV:-PLATFORM_MODEL_API_KEY}"
  if [ -z "${!key_env:-}" ]; then
    log "${key_env} is unset; the harness starts without a model"
  fi

  # The model route is rendered from the environment, not baked into the image:
  # switching between the platform gateway and DeepSeek's own API is a Secret
  # change, not a rebuild. `$DSH_HOME` is a volume, so it has to happen here.
  if [ -x /usr/local/bin/render-model-route.sh ]; then
    /usr/local/bin/render-model-route.sh 2>&1 | while IFS= read -r line; do log "$line"; done
  fi

  log "starting harness on ${ip}:${HARNESS_PORT} behind ${ASSISTANT_PUBLIC_URL}"

  # The harness takes its workspace from the launch cwd, and that directory is
  # what the model's file tools are rooted at. It is not `$DSH_HOME`: sessions,
  # profiles and the launch token live there, and pointing the model's cwd at
  # its own credential store would put `.credentials.yaml` inside the sandbox.
  local workspace="${ASSISTANT_WORKSPACE:-/root/workspace}"
  mkdir -p "${workspace}"
  log "workspace ${workspace}"

  # The launch token is printed once to stdout and is the only way a browser
  # gets a session cookie. Keep stdout in a log we own, and lift the token into
  # a file the console reads over exec.
  (
    cd "${workspace}"
    exec dsh web \
      --no-open \
      --host "${ip}" \
      --port "${HARNESS_PORT}" \
      --public-url "${ASSISTANT_PUBLIC_URL}" \
      --trusted-host "${host}"
  ) >"${HARNESS_LOG}" 2>&1 &

  local pid=$!
  local waited=0
  while [ "${waited}" -lt 60 ]; do
    if grep -qo 'token=[A-Za-z0-9_-]\+' "${HARNESS_LOG}" 2>/dev/null; then
      local token
      token=$(grep -o 'token=[A-Za-z0-9_-]\+' "${HARNESS_LOG}" | head -1 | cut -d= -f2)
      printf '%s' "$token" > "${TOKEN_FILE}"
      chmod 600 "${TOKEN_FILE}"
      publish_token "$token"
      log "harness ready (pid ${pid})"
      return 0
    fi
    if ! kill -0 "${pid}" 2>/dev/null; then
      log "harness exited during startup; last lines:"
      tail -5 "${HARNESS_LOG}" >&2 || true
      return 0
    fi
    sleep 1
    waited=$((waited + 1))
  done
  log "harness did not print a launch token within ${waited}s; continuing without it"
  return 0
}

# Publish the launch token on this pod's own annotation.
#
# The console runs as a webpack bundle with no `node_modules` and cannot speak
# kube's SPDY exec handshake, so it cannot read the token file. It can read a Pod
# object, and the pod can label itself: the operator grants `get`/`patch` on this
# one pod through its service account.
#
# Failure is not fatal. Without the annotation the console reports "still
# starting" and the kubectl terminal keeps working.
publish_token() {
  local token="$1"
  local ns pod token_path api token_value
  ns="${POD_NAMESPACE:-}"
  pod="${POD_NAME:-}"
  # The projected token the operator mounts for exactly this purpose; the
  # default automount is off, so this is the pod's only API credential.
  token_path="${ASSISTANT_API_TOKEN_PATH:-/var/run/secrets/assistant/token}"

  if [ -z "$ns" ] || [ -z "$pod" ]; then
    log "POD_NAMESPACE/POD_NAME unset; the token stays in the file only"
    return 0
  fi
  if [ ! -f "$token_path" ]; then
    log "no projected API token at ${token_path}; the token stays in the file only"
    return 0
  fi

  api="https://${KUBERNETES_SERVICE_HOST}:${KUBERNETES_SERVICE_PORT}"
  local body
  body=$(printf '{"metadata":{"annotations":{"kubesphere.io/assistant-token":"%s"}}}' "$token")

  if curl -fsS --max-time 10 \
      --cacert "${ASSISTANT_API_CA_PATH:-/var/run/secrets/assistant/ca.crt}" \
      -H "Authorization: Bearer $(cat "$token_path")" \
      -H 'Content-Type: application/merge-patch+json' \
      -X PATCH --data "$body" \
      "${api}/api/v1/namespaces/${ns}/pods/${pod}" >/dev/null 2>&1; then
    log "launch token published on the pod annotation"
  else
    log "could not publish the launch token; the console will report the assistant as starting"
  fi
}

if [ "${1:-}" = "assistant" ]; then
  shift
  start_harness
  # Same keepalive as the plain mode: the container exists to be exec'd into.
  while true; do sleep 1000; done
fi

if [ "$1" = '' ]; then
  while true; do sleep 1000; done
fi

exec "$@"
