# Copyright OpenCSG, Inc. All Rights Reserved.
# SPDX-License-Identifier: APACHE-2.0
#
# Multi-arch kubectl image for:
#   - ks-installer notification-manager / monitoring post-install hooks
#   - CSGHub gitlab-shell SSH host-key Job (kubectl + jq + ssh-keygen)
#   - the console's kubectl tool Pod, which also serves the AI assistant
#
# Do not FROM a single-arch kubectl image. buildx will still emit a linux/arm64
# manifest while leaving an amd64 binary; v1.33.4-kah failed on 910c with
# "exec format error" / busybox "syntax error: unexpected '('".

# Prefer a Hub-mirrorable alpine; docker.io/library/alpine often times out in CN.
ARG ALPINE_IMAGE=public.ecr.aws/docker/library/alpine:3.22
# DeepSeek Harness: the assistant UI served beside the shell. Node 24 is the
# harness's own floor (`^24.22.3`), well above alpine 3.22's default, so it comes
# from the official image rather than apk. The `-alpine` variant is required:
# the default node image is glibc, and its binary cannot run on this musl base
# (`Error relocating /usr/local/bin/node: _ZSt4cout`).
ARG NODE_IMAGE=public.ecr.aws/docker/library/node:24-alpine

# `COPY --from` cannot expand a variable, so the node image is declared as a
# stage and referenced by name.
FROM ${NODE_IMAGE} AS node-runtime
FROM ${ALPINE_IMAGE}

# buildx sets these; do not give defaults or TARGETARCH may stay empty.
# https://github.com/docker/buildx/issues/510
ARG TARGETOS
ARG TARGETARCH
ARG KUBECTL_VERSION=v1.33.4
ARG KUBECTL_BASE_URL=https://dl.k8s.io/release
ARG DSH_VERSION=0.2.2-rc.5
ARG NPM_REGISTRY=https://registry.npmmirror.com
RUN test -n "${TARGETOS}" && test -n "${TARGETARCH}"

# 设置国内源
RUN sed -i 's/dl-cdn.alpinelinux.org/mirrors.aliyun.com/g' /etc/apk/repositories

RUN apk add --no-cache \
        bash \
        ca-certificates \
        curl \
        jq \
        libstdc++ \
        openssh-client \
    && update-ca-certificates

# Download the kubectl binary for TARGETARCH and refuse a mismatched ELF.
RUN set -eu; \
    url="${KUBECTL_BASE_URL}/${KUBECTL_VERSION}/bin/${TARGETOS}/${TARGETARCH}/kubectl"; \
    curl -fsSLo /usr/local/bin/kubectl "${url}"; \
    curl -fsSLo /tmp/kubectl.sha256 "${url}.sha256"; \
    echo "$(cat /tmp/kubectl.sha256)  /usr/local/bin/kubectl" | sha256sum -c -; \
    chmod +x /usr/local/bin/kubectl; \
    rm -f /tmp/kubectl.sha256; \
    em="$(od -An -t x1 -j 18 -N 2 /usr/local/bin/kubectl | tr -s ' ' | sed 's/^ //;s/ $//')"; \
    case "${TARGETARCH}" in \
      amd64) expect="3e 00" ;; \
      arm64) expect="b7 00" ;; \
      *) echo "unsupported TARGETARCH=${TARGETARCH}" >&2; exit 1 ;; \
    esac; \
    if [ "${em}" != "${expect}" ]; then \
      echo "kubectl ELF e_machine '${em}' != '${expect}' for ${TARGETARCH}" >&2; \
      exit 1; \
    fi; \
    kubectl version --client --output=yaml; \
    mkdir -p /tmp/etc/ssh && ssh-keygen -A -f /tmp && rm -rf /tmp/etc /root/.ssh; \
    jq --version

# Node runtime for the harness, copied from the official image so the version
# floor is the one upstream tests against rather than whatever apk ships.
COPY --from=node-runtime /usr/local/bin/node /usr/local/bin/node
COPY --from=node-runtime /usr/local/lib/node_modules/npm /usr/local/lib/node_modules/npm
RUN ln -s /usr/local/lib/node_modules/npm/bin/npm-cli.js /usr/local/bin/npm \
    && ln -s /usr/local/lib/node_modules/npm/bin/npx-cli.js /usr/local/bin/npx \
    && node --version

# The harness is installed into its own prefix, not the global one, so the
# image's default PATH does not advertise a tool the container is not running.
# `--omit=dev` keeps the 600-package tree from carrying build tooling.
RUN set -eu; \
    mkdir -p /opt/assistant; \
    cd /opt/assistant; \
    npm install --registry="${NPM_REGISTRY}" --no-audit --no-fund --omit=dev \
        "@deepseek-ai/dsh@${DSH_VERSION}"; \
    ln -s /opt/assistant/node_modules/.bin/dsh /usr/local/bin/dsh; \
    dsh --version || true; \
    rm -rf /root/.npm

# Harness state (sessions, profile, launch token). A volume mount replaces it;
# the directory only has to exist with the right owner for the image default.
RUN mkdir -p /var/lib/dsh && chmod 700 /var/lib/dsh

# The deployment's model route. Rendered at startup from the environment rather
# than baked in: switching between the platform gateway and DeepSeek's own API is
# a Secret change, not a rebuild.
COPY render-model-route.sh /usr/local/bin/render-model-route.sh
RUN chmod +x /usr/local/bin/render-model-route.sh

COPY entrypoint.sh /usr/local/bin/entrypoint.sh
RUN chmod +x /usr/local/bin/entrypoint.sh

# The harness listens here; the console reaches it through the pod network.
EXPOSE 3080

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
