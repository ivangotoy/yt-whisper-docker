#!/usr/bin/env zsh
# Set the whisper.cpp and yt-dlp pins to the latest upstream values: the
# whisper.cpp master commit and the newest yt-dlp nightly yt-dlp_linux with
# its sha256, and the current multi-arch digest of each base image tag (the
# tags stay). Rewrites the ARG defaults in both Dockerfiles and the values
# quoted in README.md; review with git diff, then build. The model pin is
# left alone.
set -e
set -o pipefail

ROOT_DIR="${0:A:h:h}"
WHISPER_CPP_GIT="https://github.com/ggml-org/whisper.cpp.git"
YT_DLP_RELEASES="https://github.com/yt-dlp/yt-dlp-nightly-builds/releases"

die() { printf '%s\n' "$*" >&2; exit 1; }

ref="$(git ls-remote "$WHISPER_CPP_GIT" refs/heads/master | cut -f1)"
[[ "$ref" =~ '^[0-9a-f]{40}$' ]] || die "whisper.cpp master commit not found: $ref"

latest="$(curl -fsSLI -o /dev/null -w '%{url_effective}' "$YT_DLP_RELEASES/latest")"
tag="${latest##*/tag/}"
[[ "$tag" =~ '^[0-9]{4}\.[0-9]{2}\.[0-9]{2}\.[0-9]+$' ]] || die "yt-dlp nightly tag not found: $latest"
url="$YT_DLP_RELEASES/download/$tag/yt-dlp_linux"

sha="$(curl -fsSL "$YT_DLP_RELEASES/download/$tag/SHA2-256SUMS" | awk '$2 == "yt-dlp_linux" { print $1 }')"
[[ "$sha" =~ '^[0-9a-f]{64}$' ]] || die "yt-dlp_linux sha256 not found for $tag"

# Every value is checked before the first file is written.
typeset -A base
for a f in UBUNTU_IMAGE Dockerfile BASE_CUDA_DEV_CONTAINER Dockerfile.nvidia BASE_CUDA_RUN_CONTAINER Dockerfile.nvidia; do
  img="$(sed -n "s|^ARG $a=\([^@]*\).*|\1|p" "$ROOT_DIR/$f")"
  [[ -n "$img" ]] || die "ARG $a not found in $f"
  digest="$(docker buildx imagetools inspect "$img" --format '{{.Manifest.Digest}}')" || die "$img: digest lookup failed"
  [[ "$digest" =~ '^sha256:[0-9a-f]{64}$' ]] || die "$img digest not found: $digest"
  base[$a]="$img@$digest"
done

for f in "$ROOT_DIR/Dockerfile" "$ROOT_DIR/Dockerfile.nvidia"; do
  sed -i -E \
    -e "s|^ARG UBUNTU_IMAGE=.*|ARG UBUNTU_IMAGE=${base[UBUNTU_IMAGE]}|" \
    -e "s|^ARG BASE_CUDA_DEV_CONTAINER=.*|ARG BASE_CUDA_DEV_CONTAINER=${base[BASE_CUDA_DEV_CONTAINER]}|" \
    -e "s|^ARG BASE_CUDA_RUN_CONTAINER=.*|ARG BASE_CUDA_RUN_CONTAINER=${base[BASE_CUDA_RUN_CONTAINER]}|" \
    -e "s|^ARG WHISPER_CPP_REF=.*|ARG WHISPER_CPP_REF=$ref|" \
    -e "s|^ARG YT_DLP_URL=.*|ARG YT_DLP_URL=\"$url\"|" \
    -e "s|^ARG YT_DLP_SHA256=.*|ARG YT_DLP_SHA256=$sha|" \
    "$f"
done
sed -i -E \
  -e "s|pinned commit \`[0-9a-f]+\`|pinned commit \`${ref[1,12]}\`|" \
  -e "s|pinned yt-dlp nightly \`[0-9.]+\`|pinned yt-dlp nightly \`$tag\`|" \
  "$ROOT_DIR/README.md"

printf 'WHISPER_CPP_REF=%s\nYT_DLP_URL=%s\nYT_DLP_SHA256=%s\n' "$ref" "$url" "$sha"
for a in UBUNTU_IMAGE BASE_CUDA_DEV_CONTAINER BASE_CUDA_RUN_CONTAINER; do
  printf '%s=%s\n' "$a" "${base[$a]}"
done
