#!/usr/bin/env zsh
set -e
set -o pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
REGISTRY="${REGISTRY:-}"
IMAGE_NAME="${IMAGE_NAME:-yt-whisper-docker}"
YT_WHISPER_MODEL="${YT_WHISPER_MODEL:-large-v3}"
BUILD_JOBS="${BUILD_JOBS:-$(nproc 2>/dev/null || printf 2)}"
NVIDIA_BUILD_JOBS="${NVIDIA_BUILD_JOBS:-24}"
CMAKE_CUDA_ARCHITECTURES="${CMAKE_CUDA_ARCHITECTURES:-75;80;86;90}"
BACKEND="${1:-all}"

# whisper.cpp ref, yt-dlp URL and the checksums default to the pins in the
# Dockerfiles; set these variables to override them (an empty *_SHA256 skips
# that check). The model checksum pin only matches large-v3, so another model
# without YT_WHISPER_MODEL_SHA256 is downloaded unverified.
pin_args=()
for v in WHISPER_CPP_REF YT_DLP_URL YT_DLP_SHA256 YT_WHISPER_MODEL_SHA256; do
  (( ${+parameters[$v]} )) && pin_args+=(--build-arg "$v=${(P)v}")
done
if (( ! ${+parameters[YT_WHISPER_MODEL_SHA256]} )) && [[ "$YT_WHISPER_MODEL" != large-v3 ]]; then
  pin_args+=(--build-arg YT_WHISPER_MODEL_SHA256=)
fi

# The base images default to the tag and digest pinned in the Dockerfiles;
# UBUNTU_IMAGE, or UBUNTU_VERSION / CUDA_VERSION for nvidia, builds from that
# tag instead, unpinned.
ubuntu_args=()
[[ -n "${UBUNTU_IMAGE:-}" ]] && ubuntu_args=(--build-arg UBUNTU_IMAGE="$UBUNTU_IMAGE")
cuda_args=()
if [[ -n "${UBUNTU_VERSION:-}" || -n "${CUDA_VERSION:-}" ]]; then
  cuda_tag="${CUDA_VERSION:-13.3.0}"
  cuda_ubuntu="${UBUNTU_VERSION:-26.04}"
  cuda_args=(
    --build-arg BASE_CUDA_DEV_CONTAINER="nvidia/cuda:${cuda_tag}-devel-ubuntu${cuda_ubuntu}"
    --build-arg BASE_CUDA_RUN_CONTAINER="nvidia/cuda:${cuda_tag}-runtime-ubuntu${cuda_ubuntu}"
  )
fi

image_tag() {
  if [[ -n "$REGISTRY" ]]; then
    printf '%s/%s:%s\n' "$REGISTRY" "$IMAGE_NAME" "$1"
  else
    printf '%s:%s\n' "$IMAGE_NAME" "$1"
  fi
}

build_cpu() {
  docker buildx build --load \
    "${ubuntu_args[@]}" \
    "${pin_args[@]}" \
    --build-arg YT_WHISPER_MODEL="$YT_WHISPER_MODEL" \
    --build-arg WHISPER_BACKEND=cpu \
    --build-arg YT_WHISPER_NO_GPU=1 \
    --build-arg BUILD_JOBS="$BUILD_JOBS" \
    -t "$(image_tag cpu)" \
    -f "$ROOT_DIR/Dockerfile" \
    "$ROOT_DIR"
}

build_amd() {
  docker buildx build --load \
    "${ubuntu_args[@]}" \
    "${pin_args[@]}" \
    --build-arg YT_WHISPER_MODEL="$YT_WHISPER_MODEL" \
    --build-arg WHISPER_BACKEND=vulkan \
    --build-arg YT_WHISPER_NO_GPU=0 \
    --build-arg BUILD_JOBS="$BUILD_JOBS" \
    -t "$(image_tag amd)" \
    -f "$ROOT_DIR/Dockerfile" \
    "$ROOT_DIR"
}

build_nvidia() {
  docker buildx build --load \
    "${cuda_args[@]}" \
    "${pin_args[@]}" \
    --build-arg YT_WHISPER_MODEL="$YT_WHISPER_MODEL" \
    --build-arg BUILD_JOBS="$NVIDIA_BUILD_JOBS" \
    --build-arg CMAKE_CUDA_ARCHITECTURES="$CMAKE_CUDA_ARCHITECTURES" \
    -t "$(image_tag nvidia)" \
    -f "$ROOT_DIR/Dockerfile.nvidia" \
    "$ROOT_DIR"
}

case "$BACKEND" in
  cpu) build_cpu ;;
  amd) build_amd ;;
  nvidia) build_nvidia ;;
  all)
    build_cpu
    build_amd
    build_nvidia
    ;;
  *)
    printf 'usage: %s [cpu|amd|nvidia|all]\n' "$0" >&2
    exit 1
    ;;
esac
