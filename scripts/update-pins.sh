#!/usr/bin/env zsh
# Set the whisper.cpp and yt-dlp pins to the latest upstream values: the
# whisper.cpp master commit and the newest yt-dlp nightly yt-dlp_linux with
# its sha256, and the current multi-arch digest of each base image tag (the
# tags stay). The SHA2-256SUMS that gives the sha256 must carry a valid
# signature of the yt-dlp release key pinned below. Rewrites the ARG defaults
# in both Dockerfiles and the values quoted in README.md; review with git
# diff, then build. The model pin is left alone.
set -e
set -o pipefail

ROOT_DIR="${0:A:h:h}"
WHISPER_CPP_GIT="https://github.com/ggml-org/whisper.cpp.git"
YT_DLP_RELEASES="https://github.com/yt-dlp/yt-dlp-nightly-builds/releases"
YT_DLP_KEY_URL="https://raw.githubusercontent.com/yt-dlp/yt-dlp/master/public.key"
# Primary key fingerprint of the yt-dlp release signing key.
YT_DLP_KEY_FPR=AC0CBBE6848D6A873464AF4E57CF65933B5A7581

die() { printf '%s\n' "$*" >&2; exit 1; }

command -v gpg >/dev/null 2>&1 || die "gpg not found in PATH"
work="$(mktemp -d)"
# The temporary keyring, the gpg-agent gpg starts for it and that agent's
# socket dir (under /run/user/UID/gnupg, named after the keyring path) go
# away on any exit, also on a signal; a signal ends the script with 128 + its
# number.
cleanup() {
  if [[ -d "$work/gnupg" ]]; then
    gpgconf --homedir "$work/gnupg" --kill all >/dev/null 2>&1 || true
    gpgconf --homedir "$work/gnupg" --remove-socketdir >/dev/null 2>&1 || true
  fi
  rm -rf -- "$work"
}
trap cleanup EXIT
trap 'cleanup; exit 129' HUP
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 141' PIPE
trap 'cleanup; exit 143' TERM

ref="$(git ls-remote "$WHISPER_CPP_GIT" refs/heads/master | cut -f1)"
[[ "$ref" =~ '^[0-9a-f]{40}$' ]] || die "whisper.cpp master commit not found: $ref"

latest="$(curl -fsSLI -o /dev/null -w '%{url_effective}' "$YT_DLP_RELEASES/latest")"
tag="${latest##*/tag/}"
[[ "$tag" =~ '^[0-9]{4}\.[0-9]{2}\.[0-9]{2}\.[0-9]+$' ]] || die "yt-dlp nightly tag not found: $latest"
url="$YT_DLP_RELEASES/download/$tag/yt-dlp_linux"

# The sha256 comes from the same SHA2-256SUMS file the signature covers, and
# the key must be exactly the pinned one, in a keyring of its own.
sums="$work/SHA2-256SUMS"
curl -fsSL -o "$sums" "$YT_DLP_RELEASES/download/$tag/SHA2-256SUMS" || die "SHA2-256SUMS download failed for $tag"
curl -fsSL -o "$sums.sig" "$YT_DLP_RELEASES/download/$tag/SHA2-256SUMS.sig" || die "SHA2-256SUMS.sig download failed for $tag"
curl -fsSL -o "$work/public.key" "$YT_DLP_KEY_URL" || die "yt-dlp release key download failed"
gnupg="$work/gnupg"
mkdir -m 700 "$gnupg"
gpg --homedir "$gnupg" --batch --quiet --import "$work/public.key" >/dev/null 2>&1 || die "yt-dlp release key import failed"
fprs="$(gpg --homedir "$gnupg" --batch --with-colons --fingerprint | awk -F: '$1 == "pub" { p = 1; next } p && $1 == "fpr" { print $10; p = 0 }')"
[[ "$fprs" == "$YT_DLP_KEY_FPR" ]] || die "yt-dlp release key is not the pinned $YT_DLP_KEY_FPR: ${fprs//$'\n'/ }"
gpg_status="$(gpg --homedir "$gnupg" --batch --status-fd 1 --verify "$sums.sig" "$sums" 2>/dev/null)" || die "SHA2-256SUMS signature check failed for $tag"
# VALIDSIG ends with the fingerprint of the primary key that made the signature.
signer="$(print -r -- "$gpg_status" | awk '$1 == "[GNUPG:]" && $2 == "VALIDSIG" { print $NF }')"
[[ "$signer" == "$YT_DLP_KEY_FPR" ]] || die "SHA2-256SUMS for $tag is not signed by $YT_DLP_KEY_FPR: ${signer:-no valid signature}"
printf 'SHA2-256SUMS of %s: good signature by %s\n' "$tag" "$YT_DLP_KEY_FPR" >&2

sha="$(awk '$2 == "yt-dlp_linux" { print $1 }' "$sums")"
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
