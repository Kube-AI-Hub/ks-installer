#!/bin/bash
set -eu -o pipefail

# Multi-arch image build via docker buildx. Requires: docker buildx, and for --push:
#   docker login <registry>
# Override: REGISTRY=... PLATFORMS=... DOCKER_PUSH=0 KUBECTL_BASE_URL=...
# Single platform local load: PLATFORMS=linux/amd64 DOCKER_PUSH=0 ./build.sh
# China mirror example:
#   KUBECTL_BASE_URL=https://kubernetes.oss-cn-hangzhou.aliyuncs.com/release ./build.sh

REGISTRY="${REGISTRY:-watering-ai-registry.cn-shanghai.cr.aliyuncs.com/kube-ai-hub}"
IMG_NAME="${IMG_NAME:-kubectl}"
PLATFORMS="${PLATFORMS:-linux/amd64,linux/arm64}"
BUILDER_NAME="${BUILDER_NAME:-ssh-init-builder}"
KUBECTL_VERSION="${KUBECTL_VERSION:-v1.33.4}"
KUBECTL_BASE_URL="${KUBECTL_BASE_URL:-https://dl.k8s.io/release}"
ALPINE_IMAGE="${ALPINE_IMAGE:-public.ecr.aws/docker/library/alpine:3.22}"
# DeepSeek Harness, served beside the shell for the console's AI assistant.
# Pinned: the console proxies its /api and /plugins routes, which a new release
# may move.
DSH_VERSION="${DSH_VERSION:-0.2.2-rc.5}"
NODE_IMAGE="${NODE_IMAGE:-public.ecr.aws/docker/library/node:24-alpine}"
NPM_REGISTRY="${NPM_REGISTRY:-https://registry.npmmirror.com}"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ -f "${ROOT_DIR}/VERSION" ]; then
    VERSION="${VERSION:-$(cat "${ROOT_DIR}/VERSION" | tr -d '\n')}"
fi
VERSION="${VERSION:-dev}"

IMG_TAG="${REGISTRY}/${IMG_NAME}:${VERSION}"

DOCKER_BUILDX_OUTPUT="--push"
if [[ "${PLATFORMS}" != *","* ]]; then
    if [[ "${DOCKER_PUSH:-1}" != "1" ]]; then
        DOCKER_BUILDX_OUTPUT="--load"
    fi
fi

echo "Building kube-ai-hub kubectl image: ${IMG_TAG}"
echo "Platforms: ${PLATFORMS}"
echo "Version: ${VERSION}"
echo "kubectl: ${KUBECTL_VERSION} from ${KUBECTL_BASE_URL}"
echo "harness: @deepseek-ai/dsh@${DSH_VERSION} on ${NODE_IMAGE}"

if ! docker buildx version &>/dev/null; then
    echo "Error: docker buildx is required"
    exit 1
fi

if ! docker buildx inspect "${BUILDER_NAME}" &>/dev/null; then
    echo "Creating buildx builder: ${BUILDER_NAME}"
    docker buildx create --name "${BUILDER_NAME}" --use
else
    docker buildx use "${BUILDER_NAME}"
fi

docker buildx inspect --bootstrap

cd "${ROOT_DIR}"

docker buildx build \
    --platform "${PLATFORMS}" \
    --build-arg "KUBECTL_VERSION=${KUBECTL_VERSION}" \
    --build-arg "KUBECTL_BASE_URL=${KUBECTL_BASE_URL}" \
    --build-arg "ALPINE_IMAGE=${ALPINE_IMAGE}" \
    --build-arg "DSH_VERSION=${DSH_VERSION}" \
    --build-arg "NODE_IMAGE=${NODE_IMAGE}" \
    --build-arg "NPM_REGISTRY=${NPM_REGISTRY}" \
    --provenance=false \
    --sbom=false \
    ${BUILD_ARGS:-} \
    --tag "${IMG_TAG}" \
    ${DOCKER_BUILDX_OUTPUT} \
    .

if [[ "${DOCKER_BUILDX_OUTPUT}" == "--push" ]]; then
    echo "Successfully built and pushed: ${IMG_TAG}"
    echo "Manifest:"
    docker buildx imagetools inspect "${IMG_TAG}"
else
    echo "Successfully built (loaded locally): ${IMG_TAG}"
fi
