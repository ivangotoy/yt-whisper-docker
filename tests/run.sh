#!/usr/bin/env zsh
# Offline regression tests for yt-whisper-docker (host wrapper) and
# yt-whisper (image entrypoint). yt-dlp, docker, ffmpeg and whisper-cli are
# replaced by stubs; nothing touches the network, Docker or a GPU.
#
#   ./tests/run.sh            run every test
#   YT_WHISPER_TEST_SH=dash ./tests/run.sh   run the entrypoint with another sh
emulate -L zsh
setopt no_unset pipe_fail

ROOT_DIR="${0:A:h:h}"
TEST_SH="${YT_WHISPER_TEST_SH:-sh}"
# The scripts read YT_WHISPER_* from the environment; a value exported in the
# caller's shell (for example YT_WHISPER_PROBE_ONLY=1) must not reach them.
unset -m 'YT_WHISPER_*'
work="$(mktemp -d "$ROOT_DIR/tests/.tmp.XXXXXX")" || exit 1
trap 'rm -rf -- "$work"' EXIT
# zsh runs no EXIT trap when a signal ends it; PIPE comes from a reader of
# the ok/FAIL lines that quit (./tests/run.sh | head).
trap 'rm -rf -- "$work"; exit 129' HUP
trap 'rm -rf -- "$work"; exit 130' INT
trap 'rm -rf -- "$work"; exit 141' PIPE
trap 'rm -rf -- "$work"; exit 143' TERM
stubs="$work/stubs"
mkdir -p "$stubs"
pass=0
fail=0
failed=()

# --- stubs -------------------------------------------------------------------

# yt-dlp: logs every call (one NUL-separated record per call), answers the
# language probe with $STUB_LANG and "downloads" a file: .$STUB_EXT (default
# m4a), or the -x --audio-format format. Download location
# follows yt-dlp rules: intermediate files go to -P temp:DIR (else the final
# dir), the final file to -P home:DIR joined with a relative -o, or the
# directory of an absolute -o.
cat >"$stubs/yt-dlp" <<'EOF'
#!/usr/bin/env zsh
{ print -rn -- "CALL"; for a in "$@"; do print -rn -- $'\0'"$a"; done; print; } >>"$STUB_LOG"
home="" temp="" tmpl="" probe=0 jar="" ext="${STUB_EXT:-m4a}" x=0
while (( $# )); do
  case "$1" in
    -x) x=1 ;;
    --audio-format) (( x )) && ext="$2"; shift ;;
    -P) case "$2" in home:*) home="${2#home:}" ;; temp:*) temp="${2#temp:}" ;; esac; shift ;;
    -o) tmpl="$2"; shift ;;
    --skip-download) probe=1 ;;
    --cookies-from-browser) [[ -n "$2" ]] || { print -u2 "yt-dlp stub: empty browser"; exit 2; }; shift ;;
    --cookies) [[ -f "$2" ]] || exit 2; jar="$2"; shift ;;
  esac
  shift
done
if (( probe )); then
  [[ -n "${STUB_PROBE_FAIL:-}" ]] && exit 1
  if [[ -n "${STUB_PROBE_SLEEP:-}" ]]; then
    print -r -- $$ >"$STUB_READY"
    sleep "$STUB_PROBE_SLEEP"
    # yt-dlp saves its cookie jar on exit.
    [[ -n "$jar" ]] && print -r -- "# saved" >"$jar"
    : >"$STUB_READY.done"
  fi
  print -r -- "${STUB_LANG:-en}"
  exit 0
fi
[[ -n "${STUB_DOWNLOAD_FAIL:-}" ]] && exit 1
print -r -- "NICE $(nice)" >>"$STUB_LOG.nice"
name="Test_Title-abc123.$ext"
if [[ "$tmpl" == /* ]]; then final_dir="${tmpl:h}"; else final_dir="${home:-$PWD}"; fi
part_dir="${temp:-$final_dir}"
mkdir -p "$part_dir" "$final_dir"
print -r -- "partial" >"$part_dir/$name.part"
if [[ -n "${STUB_DOWNLOAD_SLEEP:-}" ]]; then
  print -r -- $$ >"$STUB_READY"
  sleep "$STUB_DOWNLOAD_SLEEP"
  : >"$STUB_READY.done"
  exit 1
fi
mv -- "$part_dir/$name.part" "$final_dir/$name"
print -r -- "$final_dir/$name"
EOF

# docker: "run" emulates the container: it reads -v SRC:/out and the -e
# variables, records what it saw, then runs the container script (the
# wrapper's sh -c text) with $STUB_SH, /out mapped to SRC and the ffmpeg and
# whisper-cli stubs on PATH.
cat >"$stubs/docker" <<'EOF'
#!/usr/bin/env zsh
case "$1" in
  kill) print -r -- "KILL $2" >>"$STUB_DOCKER_LOG"; : >"$STUB_READY.killed"; exit 0 ;;
  image|pull) [[ -z "${STUB_NO_IMAGE:-}" ]]; exit $? ;;
  run) ;;
  *) exit 0 ;;
esac
shift
src="" ; typeset -A env
while (( $# )); do
  case "$1" in
    # Like docker: -v splits on ':', --mount is one CSV record.
    -v) src="${2%%:/out}"; [[ "$src" != *:* ]] || { print -u2 "docker: invalid mode: /out"; exit 125; }; shift ;;
    --mount)
      [[ "$2" == 'type=bind,"source='*'",target=/out' ]] || exit 125
      src="${${2#type=bind,\"source=}%\",target=/out}"; src="${src//\"\"/\"}"; shift ;;
    -e) env[${2%%=*}]="${2#*=}"; shift ;;
    --device|--group-add) print -r -- "$1 $2" >>"$STUB_DOCKER_LOG"; shift ;;
    --network) print -r -- "NETWORK $2" >>"$STUB_DOCKER_LOG"; shift ;;
    --name|--user|--gpus|--entrypoint) shift ;;
    -*) ;;
    *) break ;;
  esac
  shift
done
script="${3-}"
{
  (( ${+env[WHISPER_LANG]} )) && print -r -- "WHISPER_LANG=${env[WHISPER_LANG]}"
  (( ${+env[REL]} )) && print -r -- "REL=${env[REL]}"
  cookies=("$src"/.yt-whisper-cookies.*(N))
  print -r -- "COOKIE_FILES=${#cookies}"
} >>"$STUB_DOCKER_LOG"
if [[ -n "${env[CLIP]:-}" ]]; then
  # The language detection container (whisper-cli -dl on a clip).
  print -r -- "DETECT ${env[CLIP]}" >>"$STUB_DOCKER_LOG"
  if [[ -n "${STUB_DETECT_SLEEP:-}" ]]; then
    print -r -- $$ >"$STUB_READY"
    for i in {1..100}; do [[ -e "$STUB_READY.killed" ]] && exit 137; sleep 0.1; done
    : >"$STUB_READY.done"
  fi
elif [[ -n "${STUB_DOCKER_SLEEP:-}" ]]; then
  # A container that runs until docker kill.
  mkdir -p "$src/wav"
  print -r -- "wav" >"$src/wav/${env[STEM]}.wav"
  print -r -- $$ >"$STUB_READY"
  for i in {1..100}; do [[ -e "$STUB_READY.killed" ]] && exit 137; sleep 0.1; done
  : >"$STUB_READY.done"
  exit 0
fi
# Like a container: only the -e variables, plus PATH and the stub settings.
cenv=(PATH="$PATH" STUB_OUT="$src")
for k in ${(k)parameters[(I)STUB_*]}; do cenv+=("$k=${(P)k}"); done
for k in ${(k)env}; do cenv+=("$k=${env[$k]}"); done
exec env -i "${cenv[@]}" "${STUB_SH:-sh}" -c "${script//\"\/out\//\"\$STUB_OUT/}"
EOF

# ffmpeg and whisper-cli for the image entrypoint.
cat >"$stubs/ffmpeg" <<'EOF'
#!/usr/bin/env sh
in=""
prev=""
for a; do [ "$prev" = -i ] && in="$a"; prev="$a"; last="$a"; done
[ -f "$in" ] || { echo "ffmpeg stub: no input $in" >&2; exit 1; }
[ -z "${STUB_FFMPEG_STDERR:-}" ] || printf '%s\n' "$STUB_FFMPEG_STDERR" >&2
printf 'wav\n' >"$last"
EOF
# whisper-cli writes the output files its -o* flags ask for; every call's
# arguments go to $STUB_WHISPER_LOG.args.
cat >"$stubs/whisper-cli" <<'EOF'
#!/usr/bin/env sh
printf '%s\n' "$*" >>"$STUB_WHISPER_LOG.args"
lang="" of="" dl=0 exts=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    -l) lang="$2"; shift ;;
    -of) of="$2"; shift ;;
    -dl) dl=1 ;;
    -otxt) exts="$exts txt" ;;
    -osrt) exts="$exts srt" ;;
    -ovtt) exts="$exts vtt" ;;
    -oj) exts="$exts json" ;;
    -ocsv) exts="$exts csv" ;;
    -olrc) exts="$exts lrc" ;;
  esac
  shift
done
if [ "$dl" = 1 ]; then
  printf 'DETECT\n' >>"$STUB_WHISPER_LOG"
  if [ -n "${STUB_DETECT_SLEEP:-}" ]; then
    echo "$$" >"$STUB_READY"
    sleep "$STUB_DETECT_SLEEP"
    : >"$STUB_READY.done"
  fi
  printf 'whisper_full_with_state: auto-detected language: %s (p = 0.9)\n' "${STUB_DETECT_LANG-en}" >&2
  exit 0
fi
printf 'LANG=%s\n' "$lang" >>"$STUB_WHISPER_LOG"
if [ -n "${STUB_WHISPER_SLEEP:-}" ]; then
  echo "$$" >"$STUB_READY"
  sleep "$STUB_WHISPER_SLEEP"
  : >"$STUB_READY.done"
fi
printf '%s\n' "${STUB_WHISPER_LOG_TEXT:-whisper_backend_init_gpu: using Vulkan0 backend}"
# whisper-cli exits 0 without a transcript for a language it does not know.
[ -z "${STUB_NO_TRANSCRIPT:-}" ] || exit 0
for e in $exts; do
  case "$e" in
    txt) printf 'text\n' >"$of.txt" ;;
    *) : >"$of.$e" ;;
  esac
done
EOF
# curl, gpg and git for scripts/update-pins.sh: the latest yt-dlp nightly,
# its SHA2-256SUMS, signature and release key, and the whisper.cpp master
# commit, all made up.
mkdir -p "$stubs/pins"
cat >"$stubs/pins/curl" <<'EOF'
#!/usr/bin/env zsh
out="" url=""
while (( $# )); do
  case "$1" in
    -w) print -rn -- "https://github.com/yt-dlp/yt-dlp-nightly-builds/releases/tag/2031.01.02.030405"; exit 0 ;;
    -o) out="$2"; shift ;;
    -*) ;;
    *) url="$1" ;;
  esac
  shift
done
[[ -n "$out" ]] || out=/dev/stdout
case "$url" in
  */2031.01.02.030405/SHA2-256SUMS)
    { print -r -- "${STUB_PIN_SHA-$(printf 'ab%.0s' {1..32})}  yt-dlp_linux"
      print -r -- "$(printf 'cd%.0s' {1..32})  yt-dlp_linux.zip"; } >"$out" ;;
  */2031.01.02.030405/SHA2-256SUMS.sig) [[ -z "${STUB_PIN_NO_SIG:-}" ]] || exit 22; print -r -- "made-up signature" >"$out" ;;
  https://raw.githubusercontent.com/yt-dlp/yt-dlp/master/public.key) print -r -- "made-up key" >"$out" ;;
  *) exit 22 ;;
esac
EOF
# gpg: answers with made-up keys and signatures. STUB_GPG_FPRS lists the
# primary keys the imported key file holds, STUB_GPG_SIGNER the primary key
# of a good signature, STUB_GPG_BAD_SIG makes the signature bad. Every call
# must name a --homedir that exists; it is logged to $STUB_GPG_LOG.
cat >"$stubs/pins/gpg" <<'EOF'
#!/usr/bin/env zsh
pin=AC0CBBE6848D6A873464AF4E57CF65933B5A7581
home="" mode=""
while (( $# )); do
  case "$1" in
    --homedir) home="$2"; shift ;;
    --import) mode=import ;;
    --fingerprint) mode=fpr ;;
    --verify) mode=verify ;;
  esac
  shift
done
print -r -- "$mode $home" >>"$STUB_GPG_LOG"
[[ -n "$home" && -d "$home" ]] || exit 2
if [[ $mode == verify && -n "${STUB_GPG_SLEEP:-}" ]]; then
  print -r -- $$ >"$STUB_READY"
  sleep "$STUB_GPG_SLEEP"
  : >"$STUB_READY.done"
fi
case "$mode" in
  import) exit 0 ;;
  fpr)
    for f in ${=STUB_GPG_FPRS-$pin}; do
      print -r -- "pub:-:4096:1:0123456789ABCDEF:1700000000:::-:::scESC::::::23::0:"
      print -r -- "fpr:::::::::$f:"
      print -r -- "sub:-:4096:1:FEDCBA9876543210:1700000000::::::s::::::23:"
      print -r -- "fpr:::::::::$(printf '0F%.0s' {1..20}):"
    done ;;
  verify)
    if [[ -n "${STUB_GPG_BAD_SIG:-}" ]]; then
      print -r -- "[GNUPG:] BADSIG 0123456789ABCDEF made-up"
      exit 1
    fi
    print -r -- "[GNUPG:] GOODSIG 0123456789ABCDEF made-up"
    print -r -- "[GNUPG:] VALIDSIG $(printf '0F%.0s' {1..20}) 2031-01-02 1924991045 0 4 0 1 10 00 ${STUB_GPG_SIGNER-$pin}" ;;
esac
EOF
# gpgconf: logs the call, for the gpg-agent of the temporary keyring and its
# socket dir; a call whose --homedir no longer exists is marked.
cat >"$stubs/pins/gpgconf" <<'EOF'
#!/usr/bin/env zsh
gone=""
[[ "$1" == --homedir && ! -d "$2" ]] && gone=" (homedir gone)"
print -r -- "gpgconf $*$gone" >>"$STUB_GPG_LOG.gpgconf"
EOF
cat >"$stubs/pins/docker" <<'EOF'
#!/usr/bin/env zsh
# docker buildx imagetools inspect IMAGE --format ...: a made-up index digest.
print -r -- "${STUB_PIN_DIGEST-sha256:$(printf 'ef%.0s' {1..32})}"
EOF
# docker for scripts/build.sh: logs each call.
mkdir -p "$stubs/build"
cat >"$stubs/build/docker" <<'EOF'
#!/usr/bin/env zsh
print -r -- "BUILD $*" >>"$STUB_DOCKER_LOG"
EOF
cat >"$stubs/pins/git" <<'EOF'
#!/usr/bin/env zsh
print -r -- "$(printf '12%.0s' {1..20})"$'\t'"refs/heads/master"
EOF
chmod +x "$stubs"/* "$stubs"/pins/* "$stubs"/build/*

# --- helpers -----------------------------------------------------------------

# new_case NAME: fresh HOME, output dir and logs for one test.
new_case() {
  case_dir="$work/$1"
  mkdir -p "$case_dir/home" "$case_dir/out"
  export HOME="$case_dir/home"
  unset XDG_CONFIG_HOME
  export STUB_LOG="$case_dir/yt-dlp.calls" STUB_DOCKER_LOG="$case_dir/docker.calls"
  export STUB_WHISPER_LOG="$case_dir/whisper.calls" STUB_READY="$case_dir/ready"
  : >"$STUB_LOG"; : >"$STUB_DOCKER_LOG"; : >"$STUB_WHISPER_LOG"
  rm -f -- "$STUB_READY" "$STUB_READY.done" "$STUB_READY.killed"
  export STUB_GPG_LOG="$case_dir/gpg.calls"
  unset STUB_PROBE_SLEEP STUB_DOCKER_SLEEP STUB_WHISPER_LOG_TEXT STUB_NO_IMAGE STUB_LANG STUB_PROBE_FAIL STUB_DOWNLOAD_FAIL STUB_DOWNLOAD_SLEEP STUB_WHISPER_SLEEP STUB_DETECT_LANG STUB_DETECT_SLEEP STUB_NO_TRANSCRIPT STUB_FFMPEG_STDERR STUB_GPG_SLEEP \
    YT_WHISPER_LANG YT_WHISPER_COOKIES YT_WHISPER_COOKIES_FROM_BROWSER YT_WHISPER_KEEP_TEMP
  export PATH="$stubs:$ORIG_PATH"
}

ok() { pass=$((pass + 1)); print -r -- "ok   $current"; }
bad() { fail=$((fail + 1)); failed+=("$current"); print -r -- "FAIL $current: $*"; }

run_wrapper() { YT_WHISPER_OUTPUT_DIR="$case_dir/out" "$ROOT_DIR/yt-whisper-docker" "$@" >"$case_dir/stdout" 2>"$case_dir/stderr"; }
run_entry() { YT_WHISPER_OUTPUT_DIR="$case_dir/out" YT_WHISPER_MODEL_FILE="$case_dir/model.bin" "$TEST_SH" "$ROOT_DIR/yt-whisper" "$@" >"$case_dir/stdout" 2>"$case_dir/stderr"; }

# stub_stopped: the stub that wrote its pid to STUB_READY is gone and never
# got past its sleep.
stub_stopped() { ! kill -0 "$(<$STUB_READY)" 2>/dev/null && [[ ! -e "$STUB_READY.done" ]]; }

# wait_ready: wait up to 10 s for a stub to signal that it is running.
wait_ready() {
  local i
  for i in {1..100}; do [[ -e "$STUB_READY" ]] && return 0; sleep 0.1; done
  return 1
}

ORIG_PATH="$PATH"
# The docker stub runs the wrapper's container scripts with the same sh.
export STUB_SH="$TEST_SH"
URL='https://www.youtube.com/watch?v=abc123'

# --- tests -------------------------------------------------------------------

current="wrapper: no browser profile means no --cookies-from-browser call"
new_case no-browser
run_wrapper cpu "$URL"
rc=$?
if (( rc != 0 )); then bad "rc=$rc $(<$case_dir/stderr)"
elif grep -q -- '--cookies-from-browser' "$STUB_LOG"; then bad "called: $(tr '\0' ' ' <"$STUB_LOG")"
elif (( $(grep -c '^CALL' "$STUB_LOG") != 2 )); then bad "expected 2 yt-dlp calls, got $(grep -c '^CALL' "$STUB_LOG")"
else ok; fi


current="wrapper: download runs at the wrapper's own priority"
new_case wrapper-nice
run_wrapper cpu "$URL"
rc=$?
if (( rc != 0 )); then bad "rc=$rc $(<$case_dir/stderr)"
elif [[ "$(<$STUB_LOG.nice)" != "NICE $(nice)" ]]; then bad "$(<$STUB_LOG.nice), test runs at $(nice)"
else ok; fi

current="wrapper: a browser profile that works is probed once and reused"
new_case wrapper-browser
mkdir -p "$HOME/.mozilla/firefox/abc.default"; : >"$HOME/.mozilla/firefox/abc.default/cookies.sqlite"
STUB_LANG=de run_wrapper cpu "$URL"
rc=$?
if (( rc != 0 )); then bad "rc=$rc $(<$case_dir/stderr)"
elif ! grep -qx "COOKIE_SOURCE=auto:browser:firefox:$HOME/.mozilla/firefox/abc.default" "$case_dir/stdout"; then bad "$(<$case_dir/stdout)"
elif ! grep -qx 'WHISPER_LANG=de' "$STUB_DOCKER_LOG"; then bad "$(<$STUB_DOCKER_LOG)"
elif (( $(grep -c '^CALL' "$STUB_LOG") != 2 )); then bad "expected 2 yt-dlp calls, got $(grep -c '^CALL' "$STUB_LOG")"
elif [[ -n "$(print -rl -- "$case_dir"/out/.yt-whisper-probe.*(N))" ]]; then bad "probe file left"
else ok; fi

current="wrapper: a Firefox profile in ~/.config/mozilla (Firefox 147+) is found"
new_case wrapper-browser-xdg
mkdir -p "$HOME/.config/mozilla/firefox/abc.default"; : >"$HOME/.config/mozilla/firefox/abc.default/cookies.sqlite"
run_wrapper cpu "$URL"
rc=$?
if (( rc != 0 )); then bad "rc=$rc $(<$case_dir/stderr)"
elif ! grep -qx "COOKIE_SOURCE=auto:browser:firefox:$HOME/.config/mozilla/firefox/abc.default" "$case_dir/stdout"; then bad "$(<$case_dir/stdout)"
else ok; fi

current="wrapper: Firefox profiles under XDG_CONFIG_HOME, Flatpak and Snap are found"
msg=""
for dir in xdg/mozilla/firefox .var/app/org.mozilla.firefox/config/mozilla/firefox .var/app/org.mozilla.firefox/.mozilla/firefox snap/firefox/common/.mozilla/firefox; do
  new_case "wrapper-browser-${dir//\//-}"
  mkdir -p "$HOME/$dir/abc.default"; : >"$HOME/$dir/abc.default/cookies.sqlite"
  XDG_CONFIG_HOME="$HOME/xdg" run_wrapper cpu "$URL"
  rc=$?
  (( rc == 0 )) && grep -qx "COOKIE_SOURCE=auto:browser:firefox:$HOME/$dir/abc.default" "$case_dir/stdout" || msg+="$dir: rc=$rc $(grep COOKIE_SOURCE "$case_dir/stdout"); "
done
if [[ -n "$msg" ]]; then bad "$msg"; else ok; fi

current="wrapper: a browser profile whose probe fails is not used"
new_case wrapper-browser-fail
mkdir -p "$HOME/.mozilla/firefox/abc.default"; : >"$HOME/.mozilla/firefox/abc.default/cookies.sqlite"
STUB_PROBE_FAIL=1 run_wrapper cpu "$URL"
rc=$?
if (( rc != 0 )); then bad "rc=$rc $(<$case_dir/stderr)"
elif ! grep -qx 'COOKIE_SOURCE=none' "$case_dir/stdout"; then bad "$(<$case_dir/stdout)"
elif grep -a 'after_move' "$STUB_LOG" | grep -q -- '--cookies-from-browser'; then bad "download used the browser: $(tr '\0' ' ' <"$STUB_LOG")"
else ok; fi

current="wrapper: Javanese (jv/jw) reaches whisper as jw"
new_case wrapper-jv
STUB_LANG=jv run_wrapper cpu "$URL"
rc=$?
if (( rc != 0 )); then bad "rc=$rc"
elif ! grep -qx 'WHISPER_LANG=jw' "$STUB_DOCKER_LOG"; then bad "$(<$STUB_DOCKER_LOG)"
else ok; fi


current="wrapper: detected language whisper does not know falls back to auto"
new_case wrapper-unknown
STUB_LANG=zxx run_wrapper cpu "$URL"
rc=$?
if (( rc != 0 )); then bad "rc=$rc"
elif ! grep -qx 'WHISPER_LANG=auto' "$STUB_DOCKER_LOG"; then bad "$(<$STUB_DOCKER_LOG)"
else ok; fi


current="wrapper: forced unsupported language fails before the download"
new_case wrapper-forced-unknown
YT_WHISPER_LANG=zxx STUB_LANG=zxx run_wrapper cpu "$URL"
rc=$?
if (( rc != 2 )); then bad "rc=$rc"
elif grep -q -- 'after_move' "$STUB_LOG"; then bad "download ran"
else ok; fi


current="wrapper: no language in the metadata: whisper's language guards a forced one"
new_case wrapper-nolang-mismatch
STUB_LANG=NA STUB_DETECT_LANG=en YT_WHISPER_LANG=de run_wrapper cpu "$URL"
rc=$?
if (( rc != 1 )); then bad "rc=$rc $(<$case_dir/stdout)"
elif ! grep -q 'language mismatch: detected=en requested=de' "$case_dir/stderr"; then bad "$(<$case_dir/stderr)"
elif ! grep -qx 'LANGUAGE_SOURCE=whisper' "$case_dir/stdout"; then bad "$(<$case_dir/stdout)"
elif grep -q '^WHISPER_LANG=' "$STUB_DOCKER_LOG"; then bad "transcription ran"
elif [[ -n "$(cd "$case_dir/out/audio" && find . -mindepth 1)" ]]; then bad "audio dir not empty"
else ok; fi

current="wrapper: no language in the metadata, whisper agrees with the forced one"
new_case wrapper-nolang-match
STUB_LANG=NA STUB_DETECT_LANG=de YT_WHISPER_LANG=de run_wrapper cpu "$URL"
rc=$?
if (( rc != 0 )); then bad "rc=$rc $(<$case_dir/stderr)"
elif ! grep -qx 'DETECT Test_Title-abc123.m4a' "$STUB_DOCKER_LOG" || ! grep -qx 'WHISPER_LANG=de' "$STUB_DOCKER_LOG"; then bad "$(<$STUB_DOCKER_LOG)"
elif [[ -n "$(cd "$case_dir/out/audio" && find . -mindepth 1 -name '.yt-whisper*')" ]]; then bad "temp dir left"
else ok; fi

current="wrapper: cookie copy stays out of the language detection container"
new_case wrapper-nolang-cookie
print -r -- "# Netscape HTTP Cookie File" >"$case_dir/cookies.txt"
STUB_LANG=NA STUB_DETECT_LANG=de YT_WHISPER_LANG=de YT_WHISPER_COOKIES="$case_dir/cookies.txt" run_wrapper cpu "$URL"
rc=$?
if (( rc != 0 )); then bad "rc=$rc $(<$case_dir/stderr)"
elif ! grep -q '^DETECT ' "$STUB_DOCKER_LOG"; then bad "no detection: $(<$STUB_DOCKER_LOG)"
elif grep '^COOKIE_FILES=' "$STUB_DOCKER_LOG" | grep -qvx 'COOKIE_FILES=0'; then bad "cookie copy visible in /out: $(<$STUB_DOCKER_LOG)"
else ok; fi

current="wrapper: a failed metadata probe still runs whisper's guard on a forced language"
new_case wrapper-probefail-mismatch
STUB_PROBE_FAIL=1 STUB_DETECT_LANG=en YT_WHISPER_LANG=de run_wrapper cpu "$URL"
rc=$?
if (( rc != 1 )); then bad "rc=$rc $(<$case_dir/stdout)"
elif ! grep -q 'language mismatch: detected=en requested=de' "$case_dir/stderr"; then bad "$(<$case_dir/stderr)"
elif grep -q '^WHISPER_LANG=' "$STUB_DOCKER_LOG"; then bad "transcription ran"
else ok; fi

current="wrapper: SIGTERM during language detection kills the container, leaves no clip"
new_case wrapper-nolang-signal
STUB_LANG=NA STUB_DETECT_SLEEP=1 YT_WHISPER_LANG=de YT_WHISPER_OUTPUT_DIR="$case_dir/out" "$ROOT_DIR/yt-whisper-docker" cpu "$URL" >"$case_dir/stdout" 2>"$case_dir/stderr" &
pid=$!
if ! wait_ready; then bad "stub never started"; kill -TERM $pid 2>/dev/null
else
  kill -TERM $pid
  wait $pid
  rc=$?
  left="$(cd "$case_dir/out/audio" && find . -mindepth 1)"
  if (( rc != 143 )); then bad "rc=$rc"
  elif ! grep -q '^KILL yt-whisper-' "$STUB_DOCKER_LOG"; then bad "no docker kill: $(<$STUB_DOCKER_LOG)"
  elif [[ -n "$left" ]]; then bad "left: $left"
  elif ! stub_stopped; then bad "container ran on after the signal"
  else ok; fi
fi

current="wrapper: forced tl on a video labelled fil runs as tl"
new_case wrapper-fil
YT_WHISPER_LANG=tl STUB_LANG=fil run_wrapper cpu "$URL"
rc=$?
if (( rc != 0 )); then bad "rc=$rc $(<$case_dir/stderr)"
elif ! grep -qx 'WHISPER_LANG=tl' "$STUB_DOCKER_LOG"; then bad "$(<$STUB_DOCKER_LOG)"
else ok; fi

current="wrapper: cookie copy is gone before the container starts"
new_case wrapper-cookie
print -r -- "# Netscape HTTP Cookie File" >"$case_dir/cookies.txt"
YT_WHISPER_COOKIES="$case_dir/cookies.txt" run_wrapper cpu "$URL"
rc=$?
if (( rc != 0 )); then bad "rc=$rc $(<$case_dir/stderr)"
elif ! grep -qx 'COOKIE_FILES=0' "$STUB_DOCKER_LOG"; then bad "cookie copy visible in /out: $(<$STUB_DOCKER_LOG)"
elif [[ -n "$(print -rl -- "$case_dir"/out/.yt-whisper-cookies.*(N))" ]]; then bad "cookie copy left"
else ok; fi


current="wrapper: SIGTERM during download leaves no partial file"
new_case wrapper-part
STUB_DOWNLOAD_SLEEP=3 YT_WHISPER_OUTPUT_DIR="$case_dir/out" setsid "$ROOT_DIR/yt-whisper-docker" cpu "$URL" >"$case_dir/stdout" 2>"$case_dir/stderr" &
pid=$!
if ! wait_ready; then bad "stub never started"; kill -TERM -- -$pid 2>/dev/null
else
  kill -TERM -- -$pid
  wait $pid
  rc=$?
  left="$(cd "$case_dir/out" && find . -type f -o -type d -name '.yt-whisper*' | sort)"
  if (( rc != 143 )); then bad "rc=$rc"
  elif [[ -n "$left" ]]; then bad "left: $left"
  else ok; fi
fi


current="wrapper: SIGTERM to the wrapper alone during download stops yt-dlp"
new_case wrapper-part-pid
STUB_DOWNLOAD_SLEEP=5 YT_WHISPER_OUTPUT_DIR="$case_dir/out" "$ROOT_DIR/yt-whisper-docker" cpu "$URL" >"$case_dir/stdout" 2>"$case_dir/stderr" &
pid=$!
if ! wait_ready; then bad "stub never started"; kill -TERM $pid 2>/dev/null
else
  kill -TERM $pid
  wait $pid
  rc=$?
  left="$(cd "$case_dir/out" && find . -type f -o -type d -name '.yt-whisper*' | sort)"
  if (( rc != 143 )); then bad "rc=$rc"
  elif [[ -n "$left" ]]; then bad "left: $left"
  elif ! stub_stopped; then bad "yt-dlp ran on after the signal"
  else ok; fi
fi

current="wrapper: SIGINT during transcription kills the container, removes audio and wav"
new_case wrapper-docker-int
STUB_DOCKER_SLEEP=1 YT_WHISPER_OUTPUT_DIR="$case_dir/out" "$ROOT_DIR/yt-whisper-docker" cpu "$URL" >"$case_dir/stdout" 2>"$case_dir/stderr" &
pid=$!
if ! wait_ready; then bad "stub never started"; kill -TERM $pid 2>/dev/null
else
  kill -INT $pid
  wait $pid
  rc=$?
  left="$(cd "$case_dir/out" && find audio wav -type f | sort)"
  if (( rc != 130 )); then bad "rc=$rc"
  elif ! grep -q '^KILL yt-whisper-' "$STUB_DOCKER_LOG"; then bad "no docker kill: $(<$STUB_DOCKER_LOG)"
  elif [[ -n "$left" ]]; then bad "left: $left"
  elif ! stub_stopped; then bad "container ran on after the signal"
  else ok; fi
fi

current="wrapper: output dir with a colon, comma and quote reaches the container"
new_case wrapper-colon
YT_WHISPER_OUTPUT_DIR="$case_dir/out/run 10:00,a\"b" "$ROOT_DIR/yt-whisper-docker" cpu "$URL" >"$case_dir/stdout" 2>"$case_dir/stderr"
rc=$?
if (( rc != 0 )); then bad "rc=$rc $(<$case_dir/stderr)"
elif [[ ! -f "$case_dir/out/run 10:00,a\"b/transcripts/Test_Title-abc123.txt" ]]; then bad "no transcript"
else ok; fi

current="wrapper: amd adds each /dev/dri node group once"
new_case wrapper-amd-groups
mkdir -p "$case_dir/dri"; : >"$case_dir/dri/renderD128"; : >"$case_dir/dri/card0"; : >"$case_dir/dri/card1"
YT_WHISPER_TEST_DRI="$case_dir/dri" run_wrapper amd "$URL"
rc=$?
if (( rc != 0 )); then bad "rc=$rc $(<$case_dir/stderr)"
elif [[ "$(grep -- '^--' "$STUB_DOCKER_LOG")" != "--device $case_dir/dri"$'\n'"--group-add $(id -g)" ]]; then bad "$(<$STUB_DOCKER_LOG)"
else ok; fi

current="wrapper: amd without /dev/dri fails before any yt-dlp call"
new_case wrapper-amd-nodri
YT_WHISPER_TEST_DRI="$case_dir/no-dri" run_wrapper amd "$URL"
rc=$?
if (( rc != 1 )); then bad "rc=$rc"
elif [[ -s "$STUB_LOG" || -e "$case_dir/out/audio" ]]; then bad "work done before the check"
else ok; fi

current="wrapper: SIGTERM during the cookie-file probe stops yt-dlp, no cookie copy left"
new_case wrapper-probe-cookie
print -r -- "# Netscape HTTP Cookie File" >"$case_dir/cookies.txt"
STUB_PROBE_SLEEP=3 YT_WHISPER_COOKIES="$case_dir/cookies.txt" YT_WHISPER_OUTPUT_DIR="$case_dir/out" "$ROOT_DIR/yt-whisper-docker" cpu "$URL" >"$case_dir/stdout" 2>"$case_dir/stderr" &
pid=$!
if ! wait_ready; then bad "stub never started"; kill -TERM $pid 2>/dev/null
else
  kill -TERM $pid
  wait $pid
  rc=$?
  for i in {1..50}; do kill -0 "$(<$STUB_READY)" 2>/dev/null || break; sleep 0.1; done
  left="$(print -rl -- "$case_dir"/out/.yt-whisper-cookies.*(N))"
  if (( rc != 143 )); then bad "rc=$rc"
  elif [[ -n "$left" ]]; then bad "cookie copy left: $left"
  elif ! stub_stopped; then bad "yt-dlp ran on after the signal"
  else ok; fi
fi

current="wrapper: missing image fails before the download"
new_case wrapper-no-image
STUB_NO_IMAGE=1 run_wrapper cpu "$URL"
rc=$?
if (( rc != 1 )); then bad "rc=$rc"
elif grep -q -- 'after_move' "$STUB_LOG"; then bad "download ran"
elif ! grep -q 'could not be pulled' "$case_dir/stderr"; then bad "$(<$case_dir/stderr)"
else ok; fi

current="wrapper: nvidia run where CUDA failed to start is an error"
new_case wrapper-nvidia-cpu
STUB_WHISPER_LOG_TEXT=$'ggml_cuda_init: failed to initialize CUDA: no CUDA-capable device is detected\nwhisper_backend_init_gpu: no GPU found' run_wrapper nvidia "$URL"
rc=$?
if (( rc != 1 )); then bad "rc=$rc"
elif ! grep -q 'CUDA backend was not verified' "$case_dir/stderr"; then bad "$(<$case_dir/stderr)"
else ok; fi

current="wrapper: GPU backend that failed to initialize is an error (amd, nvidia)"
new_case wrapper-gpu-init-fail
for b dev in amd Vulkan0 nvidia CUDA0; do
  mkdir -p "$case_dir/dri"; : >"$case_dir/dri/renderD128"
  STUB_WHISPER_LOG_TEXT="whisper_backend_init_gpu: using $dev backend"$'\n'"whisper_backend_init_gpu: failed to initialize $dev backend" \
    YT_WHISPER_TEST_DRI="$case_dir/dri" run_wrapper $b "$URL"
  rc=$?
  (( rc == 1 )) && grep -q 'backend was not verified' "$case_dir/stderr" || { bad "$b rc=$rc"; rc=fail; break; }
done
[[ $rc == fail ]] || ok

current="wrapper: nvidia run on a CUDA device passes the check"
new_case wrapper-nvidia-gpu
STUB_WHISPER_LOG_TEXT=$'ggml_cuda_init: found 1 CUDA devices:\nwhisper_backend_init_gpu: using CUDA0 backend' run_wrapper nvidia "$URL"
rc=$?
if (( rc != 0 )); then bad "rc=$rc $(<$case_dir/stderr)"
else ok; fi

current="wrapper: detection and transcription containers run without a network (cpu, amd, nvidia)"
new_case wrapper-network
mkdir -p "$case_dir/dri"; : >"$case_dir/dri/renderD128"
msg=""
for b in cpu amd nvidia; do
  : >"$STUB_DOCKER_LOG"
  log_text=""
  [[ $b == nvidia ]] && log_text=$'ggml_cuda_init: found 1 CUDA devices:\nwhisper_backend_init_gpu: using CUDA0 backend'
  STUB_LANG=NA STUB_DETECT_LANG=de YT_WHISPER_LANG=de STUB_WHISPER_LOG_TEXT="$log_text" \
    YT_WHISPER_TEST_DRI="$case_dir/dri" run_wrapper $b "$URL"
  rc=$?
  runs="$(grep -c '^COOKIE_FILES=' "$STUB_DOCKER_LOG")"
  nets="$(grep -cx 'NETWORK none' "$STUB_DOCKER_LOG")"
  (( rc == 0 && runs == 2 && nets == 2 )) || msg+="$b: rc=$rc runs=$runs network-none=$nets; "
done
if [[ -n "$msg" ]]; then bad "$msg"; else ok; fi

current="Dockerfile and Dockerfile.nvidia carry the same pins"
pins() { grep -E '^ARG (WHISPER_CPP_REF|YT_WHISPER_MODEL|YT_WHISPER_MODEL_SHA256|YT_DLP_URL|YT_DLP_SHA256)=' "$1"; }
if (( $(pins "$ROOT_DIR/Dockerfile" | wc -l) != 5 )); then bad "$(pins "$ROOT_DIR/Dockerfile")"
elif [[ "$(pins "$ROOT_DIR/Dockerfile")" != "$(pins "$ROOT_DIR/Dockerfile.nvidia")" ]]; then
  bad "$(diff <(pins "$ROOT_DIR/Dockerfile") <(pins "$ROOT_DIR/Dockerfile.nvidia"))"
else ok; fi

current="Dockerfiles pin every base image by digest"
digest_re='@sha256:[0-9a-f]{64}$'
msg=""
grep -Eq "^ARG UBUNTU_IMAGE=ubuntu:[^@]+$digest_re" "$ROOT_DIR/Dockerfile" || msg+="Dockerfile UBUNTU_IMAGE; "
for a in DEV RUN; do
  grep -Eq "^ARG BASE_CUDA_${a}_CONTAINER=nvidia/cuda:[^@]+$digest_re" "$ROOT_DIR/Dockerfile.nvidia" || msg+="Dockerfile.nvidia BASE_CUDA_${a}_CONTAINER; "
done
if [[ -n "$msg" ]]; then bad "$msg"; else ok; fi

current="build.sh: the pinned base images apply unless a base variable is set"
new_case build-base
msg=""
env -u UBUNTU_IMAGE -u UBUNTU_VERSION -u CUDA_VERSION PATH="$stubs/build:$PATH" "$ROOT_DIR/scripts/build.sh" all >/dev/null 2>&1 || msg+="default rc=$?; "
(( $(grep -c '^BUILD buildx build' "$STUB_DOCKER_LOG") == 3 )) || msg+="default: not 3 builds; "
grep -Eq 'UBUNTU_IMAGE=|BASE_CUDA_' "$STUB_DOCKER_LOG" && msg+="default passes a base image: $(grep -Eo '(UBUNTU_IMAGE|BASE_CUDA_[A-Z_]+)=[^ ]*' "$STUB_DOCKER_LOG" | sort -u | tr '\n' ' '); "
: >"$STUB_DOCKER_LOG"
env -u UBUNTU_VERSION UBUNTU_IMAGE=example.invalid/ubuntu:26.04 CUDA_VERSION=13.0.0 PATH="$stubs/build:$PATH" "$ROOT_DIR/scripts/build.sh" all >/dev/null 2>&1 || msg+="override rc=$?; "
(( $(grep -c -- '--build-arg UBUNTU_IMAGE=example.invalid/ubuntu:26.04 ' "$STUB_DOCKER_LOG") == 2 )) || msg+="UBUNTU_IMAGE override not passed to cpu and amd; "
grep -q -- '--build-arg BASE_CUDA_DEV_CONTAINER=nvidia/cuda:13.0.0-devel-ubuntu26.04 --build-arg BASE_CUDA_RUN_CONTAINER=nvidia/cuda:13.0.0-runtime-ubuntu26.04 ' "$STUB_DOCKER_LOG" || msg+="CUDA_VERSION override not passed; "
: >"$STUB_DOCKER_LOG"
env -u CUDA_VERSION -u UBUNTU_IMAGE UBUNTU_VERSION=24.04 PATH="$stubs/build:$PATH" "$ROOT_DIR/scripts/build.sh" nvidia >/dev/null 2>&1 || msg+="ubuntu-version rc=$?; "
grep -q -- '--build-arg BASE_CUDA_DEV_CONTAINER=nvidia/cuda:13.3.0-devel-ubuntu24.04 --build-arg BASE_CUDA_RUN_CONTAINER=nvidia/cuda:13.3.0-runtime-ubuntu24.04 ' "$STUB_DOCKER_LOG" || msg+="UBUNTU_VERSION override not passed; "
if [[ -n "$msg" ]]; then bad "$msg"; else ok; fi

# pin_tree NAME: a copy of the files scripts/update-pins.sh rewrites.
pin_tree() {
  tree="$case_dir/$1"
  mkdir -p "$tree/scripts"
  cp -- "$ROOT_DIR/Dockerfile" "$ROOT_DIR/Dockerfile.nvidia" "$ROOT_DIR/README.md" "$tree/"
  cp -- "$ROOT_DIR/scripts/update-pins.sh" "$tree/scripts/"
}

current="update-pins: writes the latest pins to both Dockerfiles and README"
new_case pins
pin_tree tree
PATH="$stubs/pins:$PATH" "$tree/scripts/update-pins.sh" >"$case_dir/stdout" 2>"$case_dir/stderr"
rc=$?
want="ARG WHISPER_CPP_REF=$(printf '12%.0s' {1..20})
ARG YT_DLP_URL=\"https://github.com/yt-dlp/yt-dlp-nightly-builds/releases/download/2031.01.02.030405/yt-dlp_linux\"
ARG YT_DLP_SHA256=$(printf 'ab%.0s' {1..32})"
got() { grep -E '^ARG (WHISPER_CPP_REF|YT_DLP_URL|YT_DLP_SHA256)=' "$1"; }
dg="@sha256:$(printf 'ef%.0s' {1..32})"
want_base="ARG UBUNTU_IMAGE=ubuntu:26.04$dg"
want_cuda="ARG BASE_CUDA_DEV_CONTAINER=nvidia/cuda:13.3.0-devel-ubuntu26.04$dg
ARG BASE_CUDA_RUN_CONTAINER=nvidia/cuda:13.3.0-runtime-ubuntu26.04$dg"
if (( rc != 0 )); then bad "rc=$rc $(<$case_dir/stderr)"
elif [[ "$(grep '^ARG UBUNTU_IMAGE=' "$tree/Dockerfile")" != "$want_base" ]]; then bad "Dockerfile base: $(grep '^ARG UBUNTU_IMAGE=' "$tree/Dockerfile")"
elif [[ "$(grep '^ARG BASE_CUDA_' "$tree/Dockerfile.nvidia")" != "$want_cuda" ]]; then bad "Dockerfile.nvidia bases: $(grep '^ARG BASE_CUDA_' "$tree/Dockerfile.nvidia")"
elif [[ "$(got "$tree/Dockerfile")" != "$want" ]]; then bad "Dockerfile: $(got "$tree/Dockerfile")"
elif [[ "$(got "$tree/Dockerfile.nvidia")" != "$want" ]]; then bad "Dockerfile.nvidia: $(got "$tree/Dockerfile.nvidia")"
elif [[ "$(pins "$tree/Dockerfile")" != "$(pins "$tree/Dockerfile.nvidia")" ]]; then bad "pins differ"
elif [[ "$(diff "$ROOT_DIR/README.md" "$tree/README.md" | grep '^>')" != *'pinned commit `121212121212`'*'pinned yt-dlp nightly `2031.01.02.030405`'* ]]; then bad "README: $(diff "$ROOT_DIR/README.md" "$tree/README.md")"
elif (( $(diff "$ROOT_DIR/README.md" "$tree/README.md" | grep -c '^>') != 2 )); then bad "README: $(diff "$ROOT_DIR/README.md" "$tree/README.md")"
else ok; fi

current="update-pins: SHA2-256SUMS is checked in a private keyring that is removed afterwards with its agent and socket dir"
new_case pins-gpg
pin_tree tree
export STUB_GPG_LOG="$case_dir/gpg.calls"
: >"$STUB_GPG_LOG"; : >"$STUB_GPG_LOG.gpgconf"
PATH="$stubs/pins:$PATH" "$tree/scripts/update-pins.sh" >"$case_dir/stdout" 2>"$case_dir/stderr"
rc=$?
homes=(${(u)${(f)"$(cut -d' ' -f2- "$STUB_GPG_LOG")"}})
if (( rc != 0 )); then bad "rc=$rc $(<$case_dir/stderr)"
elif [[ "$(cut -d' ' -f1 "$STUB_GPG_LOG" | tr '\n' ' ')" != "import fpr verify " ]]; then bad "gpg calls: $(<$STUB_GPG_LOG)"
elif (( ${#homes} != 1 )) || [[ "${homes[1]}" == "$HOME"* || -e "${homes[1]}" ]]; then bad "keyring: ${homes[*]}"
elif [[ "$(<$STUB_GPG_LOG.gpgconf)" != "gpgconf --homedir ${homes[1]} --kill all"$'\n'"gpgconf --homedir ${homes[1]} --remove-socketdir" ]]; then bad "gpgconf calls: $(<$STUB_GPG_LOG.gpgconf)"
elif ! grep -qx 'SHA2-256SUMS of 2031.01.02.030405: good signature by AC0CBBE6848D6A873464AF4E57CF65933B5A7581' "$case_dir/stderr"; then bad "$(<$case_dir/stderr)"
else ok; fi

current="update-pins: a missing, bad or foreign signature or key changes no file"
new_case pins-gpg-bad
msg=""
other="$(printf '1E%.0s' {1..20})"
pin=AC0CBBE6848D6A873464AF4E57CF65933B5A7581
n=0
for v in STUB_PIN_NO_SIG=1 STUB_GPG_BAD_SIG=1 STUB_GPG_FPRS="$other" STUB_GPG_FPRS="$pin $other" STUB_GPG_SIGNER="$other" STUB_GPG_SIGNER=; do
  pin_tree "tree-$((++n))"
  : >"$STUB_GPG_LOG"
  env "$v" PATH="$stubs/pins:$PATH" "$tree/scripts/update-pins.sh" >"$case_dir/stdout" 2>"$case_dir/stderr"
  rc=$?
  (( rc == 1 )) || msg+="$v: rc=$rc; "
  cmp -s "$tree/Dockerfile" "$ROOT_DIR/Dockerfile" && cmp -s "$tree/Dockerfile.nvidia" "$ROOT_DIR/Dockerfile.nvidia" && cmp -s "$tree/README.md" "$ROOT_DIR/README.md" || msg+="$v: files changed; "
done
if [[ -n "$msg" ]]; then bad "$msg"; else ok; fi

current="update-pins: SIGHUP, SIGINT, SIGPIPE or SIGTERM removes the temporary keyring, stops its agent and removes its socket dir"
new_case pins-signal
msg=""
for sig code in HUP 129 INT 130 PIPE 141 TERM 143; do
  pin_tree "tree-$sig"
  : >"$STUB_GPG_LOG"; : >"$STUB_GPG_LOG.gpgconf"
  rm -f -- "$STUB_READY" "$STUB_READY.done"
  mkdir -p "$case_dir/tmp-$sig"
  TMPDIR="$case_dir/tmp-$sig" STUB_GPG_SLEEP=2 PATH="$stubs/pins:$PATH" setsid "$tree/scripts/update-pins.sh" >"$case_dir/stdout" 2>"$case_dir/stderr" &
  pid=$!
  if ! wait_ready; then msg+="$sig: gpg never started; "; kill -TERM -- -$pid 2>/dev/null; wait $pid; continue; fi
  kill -$sig -- -$pid
  wait $pid
  rc=$?
  (( rc == code )) || msg+="$sig: rc=$rc; "
  [[ -z "$(print -rl -- "$case_dir/tmp-$sig"/*(ND))" ]] || msg+="$sig: left $(print -rl -- "$case_dir/tmp-$sig"/*(ND)); "
  [[ "$(<$STUB_GPG_LOG.gpgconf)" == "gpgconf --homedir $case_dir/tmp-$sig/"*"/gnupg --kill all"$'\n'"gpgconf --homedir $case_dir/tmp-$sig/"*"/gnupg --remove-socketdir" ]] || msg+="$sig: agent or socket dir left: $(<$STUB_GPG_LOG.gpgconf); "
  cmp -s "$tree/Dockerfile" "$ROOT_DIR/Dockerfile" || msg+="$sig: Dockerfile changed; "
done
if [[ -n "$msg" ]]; then bad "$msg"; else ok; fi

current="update-pins: a missing checksum changes no file"
new_case pins-bad
pin_tree tree
STUB_PIN_SHA="" PATH="$stubs/pins:$PATH" "$tree/scripts/update-pins.sh" >"$case_dir/stdout" 2>"$case_dir/stderr"
rc=$?
if (( rc != 1 )); then bad "rc=$rc"
elif ! cmp -s "$tree/Dockerfile" "$ROOT_DIR/Dockerfile" || ! cmp -s "$tree/Dockerfile.nvidia" "$ROOT_DIR/Dockerfile.nvidia" || ! cmp -s "$tree/README.md" "$ROOT_DIR/README.md"; then bad "files changed"
else ok; fi

current="update-pins: a missing base image digest changes no file"
new_case pins-bad-digest
pin_tree tree
STUB_PIN_DIGEST="" PATH="$stubs/pins:$PATH" "$tree/scripts/update-pins.sh" >"$case_dir/stdout" 2>"$case_dir/stderr"
rc=$?
if (( rc != 1 )); then bad "rc=$rc"
elif ! cmp -s "$tree/Dockerfile" "$ROOT_DIR/Dockerfile" || ! cmp -s "$tree/Dockerfile.nvidia" "$ROOT_DIR/Dockerfile.nvidia" || ! cmp -s "$tree/README.md" "$ROOT_DIR/README.md"; then bad "files changed"
else ok; fi

current="wrapper: failed download is an error before the container step"
new_case wrapper-download-fail
STUB_DOWNLOAD_FAIL=1 run_wrapper cpu "$URL"
rc=$?
if (( rc != 1 )); then bad "rc=$rc"
elif ! grep -q 'downloaded audio not found' "$case_dir/stderr"; then bad "$(<$case_dir/stderr)"
elif [[ -s "$STUB_DOCKER_LOG" ]]; then bad "container ran"
elif [[ -n "$(cd "$case_dir/out/audio" && find . -mindepth 1)" ]]; then bad "audio dir not empty"
else ok; fi

current="entrypoint: failed download is an error before ffmpeg"
new_case entry-download-fail
: >"$case_dir/model.bin"
STUB_DOWNLOAD_FAIL=1 run_entry "$URL"
rc=$?
if (( rc != 1 )); then bad "rc=$rc"
elif ! grep -q 'downloaded audio not found' "$case_dir/stderr"; then bad "$(<$case_dir/stderr)"
elif [[ -s "$STUB_WHISPER_LOG" ]]; then bad "whisper ran"
elif [[ -n "$(cd "$case_dir/out/audio" && find . -mindepth 1)" ]]; then bad "audio dir not empty"
else ok; fi

current="entrypoint: a probe-only run whose language probe failed is an error"
new_case entry-probe-only-fail
: >"$case_dir/model.bin"
STUB_PROBE_FAIL=1 YT_WHISPER_PROBE_ONLY=1 run_entry "$URL"
rc=$?
if (( rc != 1 )); then bad "rc=$rc $(<$case_dir/stdout)"
elif ! grep -q 'language probe failed' "$case_dir/stderr"; then bad "$(<$case_dir/stderr)"
elif grep -q 'PROBE_ONLY' "$case_dir/stdout"; then bad "$(<$case_dir/stdout)"
else ok; fi

current="entrypoint: Javanese (jv) reaches whisper as jw"
new_case entry-jv
: >"$case_dir/model.bin"
STUB_LANG=jv run_entry "$URL"
rc=$?
if (( rc != 0 )); then bad "rc=$rc $(<$case_dir/stderr)"
elif ! grep -qx 'LANG=jw' "$STUB_WHISPER_LOG"; then bad "$(<$STUB_WHISPER_LOG)"
else ok; fi


current="entrypoint: detected language whisper does not know falls back to auto"
new_case entry-unknown
: >"$case_dir/model.bin"
STUB_LANG=zxx run_entry "$URL"
rc=$?
if (( rc != 0 )); then bad "rc=$rc $(<$case_dir/stderr)"
elif ! grep -qx 'LANG=auto' "$STUB_WHISPER_LOG"; then bad "$(<$STUB_WHISPER_LOG)"
else ok; fi


current="entrypoint: forced unsupported language fails before the download"
new_case entry-forced-unknown
: >"$case_dir/model.bin"
YT_WHISPER_LANG=zxx STUB_LANG=zxx run_entry "$URL"
rc=$?
if (( rc != 2 )); then bad "rc=$rc"
elif grep -q -- 'after_move' "$STUB_LOG"; then bad "download ran"
else ok; fi


current="entrypoint: no language in the metadata: whisper's language guards a forced one"
new_case entry-nolang-mismatch
: >"$case_dir/model.bin"
STUB_LANG=NA STUB_DETECT_LANG=en YT_WHISPER_LANG=de run_entry "$URL"
rc=$?
if (( rc != 1 )); then bad "rc=$rc $(<$case_dir/stdout)"
elif ! grep -q 'language mismatch: detected=en requested=de' "$case_dir/stderr"; then bad "$(<$case_dir/stderr)"
elif [[ "$(<$STUB_WHISPER_LOG)" != DETECT ]]; then bad "whisper calls: $(<$STUB_WHISPER_LOG)"
elif [[ -n "$(cd "$case_dir/out/audio" && find . -mindepth 1)" ]]; then bad "audio dir not empty"
else ok; fi

current="entrypoint: no language in the metadata, whisper agrees with the forced one"
new_case entry-nolang-match
: >"$case_dir/model.bin"
STUB_LANG=NA STUB_DETECT_LANG=de YT_WHISPER_LANG=de run_entry "$URL"
rc=$?
if (( rc != 0 )); then bad "rc=$rc $(<$case_dir/stderr)"
elif [[ "$(<$STUB_WHISPER_LOG)" != $'DETECT\nLANG=de' ]]; then bad "whisper calls: $(<$STUB_WHISPER_LOG)"
elif ! grep -qx 'LANGUAGE_SOURCE=whisper' "$case_dir"/out/logs/*.log; then bad "log: $(cat "$case_dir"/out/logs/*.log)"
else ok; fi

current="entrypoint: probe-only asks whisper when the metadata has no language"
new_case entry-probe-only-nolang
: >"$case_dir/model.bin"
STUB_LANG=NA STUB_DETECT_LANG=de YT_WHISPER_PROBE_ONLY=1 run_entry "$URL"
rc=$?
if (( rc != 0 )); then bad "rc=$rc $(<$case_dir/stderr)"
elif ! grep -qx 'WHISPER_LANGUAGE=de' "$case_dir/stdout" || ! grep -qx 'LANGUAGE_SOURCE=whisper' "$case_dir/stdout"; then bad "$(<$case_dir/stdout)"
elif [[ "$(<$STUB_WHISPER_LOG)" != DETECT ]]; then bad "whisper calls: $(<$STUB_WHISPER_LOG)"
elif [[ -n "$(cd "$case_dir/out/audio" && find . -mindepth 1)" ]]; then bad "audio dir not empty"
else ok; fi

current="entrypoint: a failed metadata probe still runs whisper's guard on a forced language"
new_case entry-probefail-mismatch
: >"$case_dir/model.bin"
STUB_PROBE_FAIL=1 STUB_DETECT_LANG=en YT_WHISPER_LANG=de run_entry "$URL"
rc=$?
if (( rc != 1 )); then bad "rc=$rc $(<$case_dir/stdout)"
elif ! grep -q 'language mismatch: detected=en requested=de' "$case_dir/stderr"; then bad "$(<$case_dir/stderr)"
elif [[ "$(<$STUB_WHISPER_LOG)" != DETECT ]]; then bad "whisper calls: $(<$STUB_WHISPER_LOG)"
else ok; fi

current="entrypoint: SIGTERM during language detection stops whisper, leaves no clip"
new_case entry-nolang-signal
: >"$case_dir/model.bin"
STUB_LANG=NA STUB_DETECT_SLEEP=5 YT_WHISPER_LANG=de YT_WHISPER_OUTPUT_DIR="$case_dir/out" YT_WHISPER_MODEL_FILE="$case_dir/model.bin" "$TEST_SH" "$ROOT_DIR/yt-whisper" "$URL" >"$case_dir/stdout" 2>"$case_dir/stderr" &
pid=$!
if ! wait_ready; then bad "stub never started"; kill $pid 2>/dev/null
else
  kill -TERM $pid
  wait $pid
  rc=$?
  left="$(cd "$case_dir/out" && find audio wav -mindepth 1 | sort)"
  if (( rc != 143 )); then bad "rc=$rc"
  elif [[ -n "$left" ]]; then bad "left: $left"
  elif ! stub_stopped; then bad "whisper-cli ran on after the signal"
  else ok; fi
fi

current="entrypoint: detected fil reaches whisper as tl"
new_case entry-fil
: >"$case_dir/model.bin"
STUB_LANG=fil run_entry "$URL"
rc=$?
if (( rc != 0 )); then bad "rc=$rc $(<$case_dir/stderr)"
elif ! grep -qx 'LANG=tl' "$STUB_WHISPER_LOG"; then bad "$(<$STUB_WHISPER_LOG)"
else ok; fi

current="entrypoint: SIGTERM during transcription stops whisper, removes audio and wav"
new_case entry-signal
: >"$case_dir/model.bin"
STUB_WHISPER_SLEEP=5 YT_WHISPER_OUTPUT_DIR="$case_dir/out" YT_WHISPER_MODEL_FILE="$case_dir/model.bin" "$TEST_SH" "$ROOT_DIR/yt-whisper" "$URL" >"$case_dir/stdout" 2>"$case_dir/stderr" &
pid=$!
if ! wait_ready; then bad "stub never started"; kill $pid 2>/dev/null
else
  kill -TERM $pid
  wait $pid
  rc=$?
  left="$(cd "$case_dir/out" && find audio wav -type f | sort)"
  if (( rc != 143 )); then bad "rc=$rc"
  elif [[ -n "$left" ]]; then bad "left: $left"
  elif ! stub_stopped; then bad "whisper-cli ran on after the signal"
  else ok; fi
fi


current="entrypoint: SIGTERM during download stops yt-dlp, leaves no partial file"
new_case entry-part
: >"$case_dir/model.bin"
STUB_DOWNLOAD_SLEEP=5 YT_WHISPER_OUTPUT_DIR="$case_dir/out" YT_WHISPER_MODEL_FILE="$case_dir/model.bin" "$TEST_SH" "$ROOT_DIR/yt-whisper" "$URL" >"$case_dir/stdout" 2>"$case_dir/stderr" &
pid=$!
if ! wait_ready; then bad "stub never started"; kill $pid 2>/dev/null
else
  kill -TERM $pid
  wait $pid
  rc=$?
  left="$(cd "$case_dir/out/audio" && find . -mindepth 1 | sort)"
  if (( rc != 143 )); then bad "rc=$rc"
  elif [[ -n "$left" ]]; then bad "left: $left"
  elif ! stub_stopped; then bad "yt-dlp ran on after the signal"
  else ok; fi
fi

current="wrapper: default run prints exactly the result lines and writes txt and srt"
new_case wrapper-ready
run_wrapper cpu "$URL"
rc=$?
o="$case_dir/out"
want="COOKIE_SOURCE=none
AUTO_LANGUAGE_RAW=en
AUTO_LANGUAGE=en
LANGUAGE_SOURCE=metadata

READY_TEXT_FILE
$o/transcripts/Test_Title-abc123.txt
READY_SRT_FILE
$o/transcripts/Test_Title-abc123.srt
READY_LOG_FILE
$o/logs/Test_Title-abc123.log"
if (( rc != 0 )); then bad "rc=$rc $(<$case_dir/stderr)"
elif [[ "$(<$case_dir/stdout)" != "$want" ]]; then bad "stdout: $(<$case_dir/stdout)"
elif [[ ! -f "$o/transcripts/Test_Title-abc123.txt" || ! -f "$o/transcripts/Test_Title-abc123.srt" ]]; then bad "transcripts: $(ls "$o/transcripts")"
else ok; fi

current="wrapper: usage errors exit 2 before any work"
new_case wrapper-usage
msg=""
for args in "" "cpu" "cpu $URL extra" "gpu $URL"; do
  run_wrapper ${=args}
  rc=$?
  (( rc == 2 )) && grep -q '^usage: ' "$case_dir/stderr" || msg+="'$args': rc=$rc; "
done
if [[ -n "$msg" ]]; then bad "$msg"
elif [[ -s "$STUB_LOG" || -e "$case_dir/out/audio" ]]; then bad "work done before the check"
else ok; fi

current="wrapper: docker or yt-dlp missing from PATH fails before any work"
new_case wrapper-no-tools
msg=""
for have miss in yt-dlp docker docker yt-dlp; do
  bin="$case_dir/bin-$miss"
  mkdir -p "$bin"
  for t in zsh realpath id tr sed; do ln -s "$(command -v $t)" "$bin/$t"; done
  ln -s "$stubs/$have" "$bin/$have"
  PATH="$bin" run_wrapper cpu "$URL"
  rc=$?
  (( rc == 1 )) && grep -qx "$miss not found in PATH" "$case_dir/stderr" || msg+="no $miss: rc=$rc $(<$case_dir/stderr); "
done
if [[ -n "$msg" ]]; then bad "$msg"
elif [[ -s "$STUB_LOG" || -e "$case_dir/out/audio" ]]; then bad "work done before the check"
else ok; fi

current="wrapper: YT_WHISPER_KEEP_TEMP=1 keeps the audio and WAV, the default removes them"
new_case wrapper-keep-temp
run_wrapper cpu "$URL"
rc=$?
left="$(cd "$case_dir/out" && find audio wav -type f | sort)"
YT_WHISPER_KEEP_TEMP=1 run_wrapper cpu "$URL"
rc2=$?
kept="$(cd "$case_dir/out" && find audio wav -type f | sort)"
if (( rc != 0 || rc2 != 0 )); then bad "rc=$rc rc2=$rc2 $(<$case_dir/stderr)"
elif [[ -n "$left" ]]; then bad "default left: $left"
elif [[ "$kept" != $'audio/Test_Title-abc123.m4a\nwav/Test_Title-abc123.wav' ]]; then bad "kept: $kept"
else ok; fi

current="wrapper: YT_WHISPER_COOKIES_FROM_BROWSER is used for every yt-dlp call, no profile lookup"
new_case wrapper-env-browser
mkdir -p "$HOME/.mozilla/firefox/abc.default"; : >"$HOME/.mozilla/firefox/abc.default/cookies.sqlite"
YT_WHISPER_COOKIES_FROM_BROWSER=chrome run_wrapper cpu "$URL"
rc=$?
calls="$(grep -ac '^CALL' "$STUB_LOG")"
with="$(tr '\0' ' ' <"$STUB_LOG" | grep -c -- ' --cookies-from-browser chrome ')"
if (( rc != 0 )); then bad "rc=$rc $(<$case_dir/stderr)"
elif ! grep -qx 'COOKIE_SOURCE=env:browser:chrome' "$case_dir/stdout"; then bad "$(<$case_dir/stdout)"
elif (( calls != 2 || with != 2 )); then bad "calls=$calls with chrome=$with: $(tr '\0' ' ' <"$STUB_LOG")"
elif grep -aq firefox "$STUB_LOG"; then bad "profile lookup ran"
else ok; fi

current="wrapper: YT_WHISPER_THREADS, MAX_CONTEXT and MODEL_FILE reach whisper-cli"
new_case wrapper-pass-through
YT_WHISPER_THREADS=3 YT_WHISPER_MAX_CONTEXT=64 YT_WHISPER_MODEL_FILE=/models/x/m.bin run_wrapper cpu "$URL"
rc=$?
args="$(grep -v -- ' -dl' "$STUB_WHISPER_LOG.args")"
if (( rc != 0 )); then bad "rc=$rc $(<$case_dir/stderr)"
elif [[ " $args " != *" -m /models/x/m.bin "*" -t 3 -ng -mc 64 "* ]]; then bad "args: $args"
else ok; fi

current="wrapper: nvidia run on the CPU passes with YT_WHISPER_REQUIRE_GPU=0"
new_case wrapper-require-gpu-0
YT_WHISPER_REQUIRE_GPU=0 STUB_WHISPER_LOG_TEXT=$'ggml_cuda_init: failed to initialize CUDA: no CUDA-capable device is detected\nwhisper_backend_init_gpu: no GPU found' run_wrapper nvidia "$URL"
rc=$?
if (( rc != 0 )); then bad "rc=$rc $(<$case_dir/stderr)"
elif ! grep -qx 'READY_TEXT_FILE' "$case_dir/stdout"; then bad "$(<$case_dir/stdout)"
else ok; fi

current="wrapper: amd run whose log shows no Vulkan device is an error"
new_case wrapper-amd-no-vulkan
mkdir -p "$case_dir/dri"; : >"$case_dir/dri/renderD128"
STUB_WHISPER_LOG_TEXT='whisper_backend_init_gpu: no GPU found' YT_WHISPER_TEST_DRI="$case_dir/dri" run_wrapper amd "$URL"
rc=$?
if (( rc != 1 )); then bad "rc=$rc"
elif ! grep -q 'AMD/Vulkan backend was not verified' "$case_dir/stderr"; then bad "$(<$case_dir/stderr)"
elif grep -q READY "$case_dir/stdout"; then bad "$(<$case_dir/stdout)"
else ok; fi

current="wrapper: whisper that writes no transcript is an error"
new_case wrapper-no-transcript
STUB_NO_TRANSCRIPT=1 run_wrapper cpu "$URL"
rc=$?
if (( rc != 1 )); then bad "rc=$rc"
elif ! grep -q '^transcript not found: ' "$case_dir/stderr"; then bad "$(<$case_dir/stderr)"
else ok; fi

current="wrapper: missing cookie file fails before any yt-dlp call"
new_case wrapper-cookie-missing
YT_WHISPER_COOKIES="$case_dir/nope.txt" run_wrapper cpu "$URL"
rc=$?
if (( rc != 1 )); then bad "rc=$rc"
elif ! grep -qx "cookie file not found: $case_dir/nope.txt" "$case_dir/stderr"; then bad "$(<$case_dir/stderr)"
elif [[ -s "$STUB_LOG" ]]; then bad "yt-dlp ran"
else ok; fi

current="entrypoint: default run prints the transcript and exactly the result lines"
new_case entry-ready
: >"$case_dir/model.bin"
run_entry "$URL"
rc=$?
o="$case_dir/out"
logs=("$o"/logs/yt-whisper-*.log(N))
want="Working...

TEXT
text

TEMP_FILES
deleted

READY_TEXT_FILE
$o/transcripts/Test_Title-abc123.txt

READY_SRT_FILE
$o/transcripts/Test_Title-abc123.srt

READY_LOG_FILE
${logs[1]-}"
if (( rc != 0 )); then bad "rc=$rc $(<$case_dir/stderr)"
elif (( ${#logs} != 1 )); then bad "logs: ${logs[*]}"
elif [[ "$(<$case_dir/stdout)" != "$want" ]]; then bad "stdout: $(<$case_dir/stdout)"
elif [[ -n "$(cd "$o" && find audio wav -type f)" ]]; then bad "temp files left"
elif [[ ! -f "$o/transcripts/Test_Title-abc123.srt" ]]; then bad "no srt"
else ok; fi

current="entrypoint: YT_WHISPER_KEEP_TEMP=1 keeps the audio and WAV"
new_case entry-keep-temp
: >"$case_dir/model.bin"
YT_WHISPER_KEEP_TEMP=1 run_entry "$URL"
rc=$?
o="$case_dir/out"
if (( rc != 0 )); then bad "rc=$rc $(<$case_dir/stderr)"
elif [[ "$(sed -n '/^TEMP_FILES$/,/^READY_TEXT_FILE$/p' "$case_dir/stdout")" != "TEMP_FILES
kept

AUDIO_FILE
$o/audio/Test_Title-abc123.m4a

WAV_FILE
$o/wav/Test_Title-abc123.wav

READY_TEXT_FILE" ]]; then bad "stdout: $(<$case_dir/stdout)"
elif [[ ! -f "$o/audio/Test_Title-abc123.m4a" || ! -f "$o/wav/Test_Title-abc123.wav" ]]; then bad "files not kept"
else ok; fi

current="entrypoint: usage errors exit 2, a missing model exits 1, both before yt-dlp"
new_case entry-usage
msg=""
for args in "" "$URL extra"; do
  : >"$case_dir/model.bin"
  run_entry ${=args}
  rc=$?
  (( rc == 2 )) && grep -qx 'usage: yt-whisper URL' "$case_dir/stderr" || msg+="'$args': rc=$rc; "
done
rm -f -- "$case_dir/model.bin"
run_entry "$URL"
rc=$?
(( rc == 1 )) && grep -qx "model not found: $case_dir/model.bin" "$case_dir/stderr" || msg+="no model: rc=$rc $(<$case_dir/stderr); "
if [[ -n "$msg" ]]; then bad "$msg"
elif [[ -s "$STUB_LOG" ]]; then bad "yt-dlp ran"
else ok; fi

current="entrypoint: a cookie file reaches yt-dlp as a copy that is removed afterwards"
new_case entry-cookie
: >"$case_dir/model.bin"
print -r -- "# Netscape HTTP Cookie File" >"$case_dir/cookies.txt"
YT_WHISPER_COOKIES="$case_dir/cookies.txt" run_entry "$URL"
rc=$?
jars=(${(f)"$(tr '\0' '\n' <"$STUB_LOG" | grep -A1 -x -- '--cookies' | grep -vx -- '--cookies' | grep -vx -- '--' | sort -u)"})
if (( rc != 0 )); then bad "rc=$rc $(<$case_dir/stderr)"
elif (( $(grep -ac '^CALL' "$STUB_LOG") != 2 || ${#jars} != 1 )); then bad "cookie args: ${jars[*]}"
elif [[ "${jars[1]}" == "$case_dir/cookies.txt" ]]; then bad "yt-dlp got the original file"
elif [[ -e "${jars[1]}" ]]; then bad "copy left: ${jars[1]}"
elif [[ "$(<$case_dir/cookies.txt)" != "# Netscape HTTP Cookie File" ]]; then bad "original changed"
else ok; fi

current="entrypoint: missing cookie file fails before any yt-dlp call and writes no log"
new_case entry-cookie-missing
: >"$case_dir/model.bin"
YT_WHISPER_COOKIES="$case_dir/nope.txt" run_entry "$URL"
rc=$?
if (( rc != 1 )); then bad "rc=$rc"
elif ! grep -qx "cookie file not found: $case_dir/nope.txt" "$case_dir/stderr"; then bad "$(<$case_dir/stderr)"
elif [[ -s "$STUB_LOG" ]]; then bad "yt-dlp ran"
elif [[ -n "$(ls -A "$case_dir/out/logs")" ]]; then bad "log left: $(ls -A "$case_dir/out/logs")"
else ok; fi

current="entrypoint: probe-only with a metadata language prints it and downloads nothing"
new_case entry-probe-only-meta
: >"$case_dir/model.bin"
STUB_LANG=de YT_WHISPER_PROBE_ONLY=1 run_entry "$URL"
rc=$?
if (( rc != 0 )); then bad "rc=$rc $(<$case_dir/stderr)"
elif [[ "$(sed -n '/^PROBE_ONLY$/,/^READY_LOG_FILE$/p' "$case_dir/stdout")" != $'PROBE_ONLY\nDETECTED_LANGUAGE_RAW=de\nDETECTED_LANGUAGE=de\nWHISPER_LANGUAGE=de\nLANGUAGE_SOURCE=metadata\n\nREADY_LOG_FILE' ]]; then bad "$(<$case_dir/stdout)"
elif (( $(grep -ac '^CALL' "$STUB_LOG") != 1 )); then bad "yt-dlp calls: $(tr '\0' ' ' <"$STUB_LOG")"
elif [[ -s "$STUB_WHISPER_LOG" ]]; then bad "whisper ran"
else ok; fi

current="build.sh: an unknown backend is a usage error with no build"
new_case build-usage
PATH="$stubs/build:$PATH" "$ROOT_DIR/scripts/build.sh" gpu >"$case_dir/stdout" 2>"$case_dir/stderr"
rc=$?
if (( rc != 1 )); then bad "rc=$rc"
elif ! grep -q '^usage: ' "$case_dir/stderr"; then bad "$(<$case_dir/stderr)"
elif [[ -s "$STUB_DOCKER_LOG" ]]; then bad "docker ran: $(<$STUB_DOCKER_LOG)"
else ok; fi

# help_names FILE: the YT_WHISPER_* names a help text lists.
help_names() { grep -oE '^  YT_WHISPER_[A-Z_]+' "$1" | sed 's/^ *//' | sort -u; }
# read_names SCRIPT EXCLUDE...: the YT_WHISPER_* variables SCRIPT expands.
read_names() {
  local f="$1"; shift
  grep -oE '\$\{?YT_WHISPER_[A-Z_]+' "$f" | sed 's/^\${\{0,1\}//' | sort -u | grep -vxF -f <(print -rl -- "$@" _)
}

current="wrapper: -h and --help print the usage and every variable it reads, and do nothing else"
new_case wrapper-help
msg=""
for opt in -h --help; do
  run_wrapper "$opt"
  rc=$?
  (( rc == 0 )) || msg+="$opt rc=$rc; "
  [[ "$(head -1 "$case_dir/stdout")" == "usage: $ROOT_DIR/yt-whisper-docker cpu|amd|nvidia URL" ]] || msg+="$opt usage line: $(head -1 "$case_dir/stdout"); "
  [[ -s "$case_dir/stderr" ]] && msg+="$opt stderr: $(<$case_dir/stderr); "
done
# YT_WHISPER_TEST_DRI is a test hook; YT_WHISPER_MODEL is read inside the
# container from the image environment, never from the host.
names="$(read_names "$ROOT_DIR/yt-whisper-docker" YT_WHISPER_TEST_DRI YT_WHISPER_MODEL)"
if [[ -n "$msg" ]]; then bad "$msg"
elif [[ "$(help_names "$case_dir/stdout")" != "$names" ]]; then bad "$(diff <(help_names "$case_dir/stdout") <(print -r -- "$names"))"
elif [[ -s "$STUB_LOG" || -e "$case_dir/out" && -n "$(ls -A "$case_dir/out")" ]]; then bad "work done"
else ok; fi

current="entrypoint: -h and --help print the usage and every variable it reads, before any check"
new_case entry-help
msg=""
for opt in -h --help; do
  run_entry "$opt"
  rc=$?
  (( rc == 0 )) || msg+="$opt rc=$rc $(<$case_dir/stderr); "
  [[ "$(head -1 "$case_dir/stdout")" == "usage: yt-whisper URL" ]] || msg+="$opt usage line: $(head -1 "$case_dir/stdout"); "
  [[ -s "$case_dir/stderr" ]] && msg+="$opt stderr: $(<$case_dir/stderr); "
done
names="$(read_names "$ROOT_DIR/yt-whisper")"
if [[ -n "$msg" ]]; then bad "$msg"
elif [[ "$(help_names "$case_dir/stdout")" != "$names" ]]; then bad "$(diff <(help_names "$case_dir/stdout") <(print -r -- "$names"))"
elif [[ -s "$STUB_LOG" || -s "$STUB_WHISPER_LOG" ]]; then bad "work done"
else ok; fi

current="wrapper: YT_WHISPER_TRANSLATE=1 makes whisper-cli translate, the default does not"
new_case wrapper-translate
run_wrapper cpu "$URL"
rc=$?
plain="$(grep -v -- ' -dl' "$STUB_WHISPER_LOG.args")"
: >"$STUB_WHISPER_LOG.args"
STUB_LANG=NA STUB_DETECT_LANG=de YT_WHISPER_LANG=de YT_WHISPER_TRANSLATE=1 run_wrapper cpu "$URL"
rc2=$?
if (( rc != 0 || rc2 != 0 )); then bad "rc=$rc rc2=$rc2 $(<$case_dir/stderr)"
elif [[ " $plain " == *" -tr "* ]]; then bad "default translates: $plain"
elif [[ "$(grep -c -- ' -tr ' "$STUB_WHISPER_LOG.args")" != 1 ]] || ! grep -- ' -tr ' "$STUB_WHISPER_LOG.args" | grep -q -- ' -l de '; then bad "args: $(<$STUB_WHISPER_LOG.args)"
elif grep -- ' -dl' "$STUB_WHISPER_LOG.args" | grep -q -- ' -tr'; then bad "detection translates"
else ok; fi

current="wrapper: a YT_WHISPER_TRANSLATE other than 0 or 1 exits 2 before any pull or yt-dlp call"
new_case wrapper-translate-bad
STUB_NO_IMAGE=1 YT_WHISPER_TRANSLATE=yes run_wrapper cpu "$URL"
rc=$?
if (( rc != 2 )); then bad "rc=$rc $(<$case_dir/stderr)"
elif ! grep -qx 'YT_WHISPER_TRANSLATE must be 0 or 1: yes' "$case_dir/stderr"; then bad "$(<$case_dir/stderr)"
elif [[ -s "$STUB_LOG" || -e "$case_dir/out/audio" ]]; then bad "work done"
else ok; fi

current="entrypoint: YT_WHISPER_TRANSLATE=1 makes whisper-cli translate, the default does not"
new_case entry-translate
: >"$case_dir/model.bin"
run_entry "$URL"
rc=$?
plain="$(<$STUB_WHISPER_LOG.args)"
: >"$STUB_WHISPER_LOG.args"
STUB_LANG=de YT_WHISPER_TRANSLATE=1 run_entry "$URL"
rc2=$?
if (( rc != 0 || rc2 != 0 )); then bad "rc=$rc rc2=$rc2 $(<$case_dir/stderr)"
elif [[ " $plain " == *" -tr "* ]]; then bad "default translates: $plain"
elif ! grep -- ' -tr ' "$STUB_WHISPER_LOG.args" | grep -q -- ' -l de '; then bad "args: $(<$STUB_WHISPER_LOG.args)"
else ok; fi

current="entrypoint: a YT_WHISPER_TRANSLATE other than 0 or 1 exits 2 before any yt-dlp call"
new_case entry-translate-bad
: >"$case_dir/model.bin"
YT_WHISPER_TRANSLATE=yes run_entry "$URL"
rc=$?
if (( rc != 2 )); then bad "rc=$rc $(<$case_dir/stderr)"
elif ! grep -qx 'YT_WHISPER_TRANSLATE must be 0 or 1: yes' "$case_dir/stderr"; then bad "$(<$case_dir/stderr)"
elif [[ -s "$STUB_LOG" || -e "$case_dir/out/audio" ]]; then bad "work done"
else ok; fi

current="wrapper: YT_WHISPER_OUTPUT_FORMATS writes each format and prints its result line in a fixed order"
new_case wrapper-formats
YT_WHISPER_OUTPUT_FORMATS=lrc,vtt,json,txt,csv,srt run_wrapper cpu "$URL"
rc=$?
t="$case_dir/out/transcripts/Test_Title-abc123"
want="
READY_TEXT_FILE
$t.txt
READY_SRT_FILE
$t.srt
READY_VTT_FILE
$t.vtt
READY_JSON_FILE
$t.json
READY_CSV_FILE
$t.csv
READY_LRC_FILE
$t.lrc
READY_LOG_FILE
$case_dir/out/logs/Test_Title-abc123.log"
if (( rc != 0 )); then bad "rc=$rc $(<$case_dir/stderr)"
elif [[ "$(sed -n '/^$/,$p' "$case_dir/stdout")" != "$want" ]]; then bad "stdout: $(<$case_dir/stdout)"
elif [[ "$(cd "$case_dir/out/transcripts" && print -l -- *(N))" != $'Test_Title-abc123.csv\nTest_Title-abc123.json\nTest_Title-abc123.lrc\nTest_Title-abc123.srt\nTest_Title-abc123.txt\nTest_Title-abc123.vtt' ]]; then bad "files: $(ls "$case_dir/out/transcripts")"
else ok; fi

current="wrapper: YT_WHISPER_OUTPUT_FORMATS=vtt writes txt and vtt only and removes older outputs of the video"
new_case wrapper-formats-vtt
mkdir -p "$case_dir/out/transcripts"
for e in txt srt vtt json csv lrc; do print -r -- old >"$case_dir/out/transcripts/Test_Title-abc123.$e"; done
YT_WHISPER_OUTPUT_FORMATS=vtt run_wrapper cpu "$URL"
rc=$?
t="$case_dir/out/transcripts/Test_Title-abc123"
if (( rc != 0 )); then bad "rc=$rc $(<$case_dir/stderr)"
elif [[ "$(grep '^READY_' "$case_dir/stdout")" != $'READY_TEXT_FILE\nREADY_VTT_FILE\nREADY_LOG_FILE' ]]; then bad "stdout: $(<$case_dir/stdout)"
elif [[ "$(cd "$case_dir/out/transcripts" && print -l -- *(N))" != $'Test_Title-abc123.txt\nTest_Title-abc123.vtt' ]]; then bad "files: $(ls "$case_dir/out/transcripts")"
elif [[ "$(<$t.txt)" != text || -s "$t.vtt" ]]; then bad "old outputs kept"
else ok; fi

current="wrapper: an unknown or empty YT_WHISPER_OUTPUT_FORMATS entry exits 2 before any pull or yt-dlp call"
new_case wrapper-formats-bad
msg=""
for v in txt,mp3 txt,,srt srt, 'txt, srt'; do
  STUB_NO_IMAGE=1 YT_WHISPER_OUTPUT_FORMATS="$v" run_wrapper cpu "$URL"
  rc=$?
  (( rc == 2 )) && grep -q "^YT_WHISPER_OUTPUT_FORMATS: unknown format '" "$case_dir/stderr" || msg+="'$v': rc=$rc $(<$case_dir/stderr); "
done
if [[ -n "$msg" ]]; then bad "$msg"
elif [[ -s "$STUB_LOG" || -e "$case_dir/out/audio" ]]; then bad "work done"
else ok; fi

current="entrypoint: YT_WHISPER_OUTPUT_FORMATS writes each format and prints its result line in a fixed order"
new_case entry-formats
: >"$case_dir/model.bin"
YT_WHISPER_OUTPUT_FORMATS=lrc,vtt,json,txt,csv,srt run_entry "$URL"
rc=$?
t="$case_dir/out/transcripts/Test_Title-abc123"
want="READY_TEXT_FILE
$t.txt

READY_SRT_FILE
$t.srt

READY_VTT_FILE
$t.vtt

READY_JSON_FILE
$t.json

READY_CSV_FILE
$t.csv

READY_LRC_FILE
$t.lrc

READY_LOG_FILE"
if (( rc != 0 )); then bad "rc=$rc $(<$case_dir/stderr)"
elif [[ "$(sed -n '/^READY_TEXT_FILE$/,/^READY_LOG_FILE$/p' "$case_dir/stdout")" != "$want" ]]; then bad "stdout: $(<$case_dir/stdout)"
elif [[ "$(cd "$case_dir/out/transcripts" && print -l -- *(N))" != $'Test_Title-abc123.csv\nTest_Title-abc123.json\nTest_Title-abc123.lrc\nTest_Title-abc123.srt\nTest_Title-abc123.txt\nTest_Title-abc123.vtt' ]]; then bad "files: $(ls "$case_dir/out/transcripts")"
else ok; fi

current="entrypoint: YT_WHISPER_OUTPUT_FORMATS=vtt writes txt and vtt only and removes older outputs of the video"
new_case entry-formats-vtt
: >"$case_dir/model.bin"
mkdir -p "$case_dir/out/transcripts"
for e in txt srt vtt json csv lrc; do print -r -- old >"$case_dir/out/transcripts/Test_Title-abc123.$e"; done
YT_WHISPER_OUTPUT_FORMATS=vtt run_entry "$URL"
rc=$?
t="$case_dir/out/transcripts/Test_Title-abc123"
if (( rc != 0 )); then bad "rc=$rc $(<$case_dir/stderr)"
elif [[ "$(grep '^READY_' "$case_dir/stdout")" != $'READY_TEXT_FILE\nREADY_VTT_FILE\nREADY_LOG_FILE' ]]; then bad "stdout: $(<$case_dir/stdout)"
elif [[ "$(cd "$case_dir/out/transcripts" && print -l -- *(N))" != $'Test_Title-abc123.txt\nTest_Title-abc123.vtt' ]]; then bad "files: $(ls "$case_dir/out/transcripts")"
elif [[ "$(<$t.txt)" != text || -s "$t.vtt" ]]; then bad "old outputs kept"
else ok; fi

current="entrypoint: an unknown or empty YT_WHISPER_OUTPUT_FORMATS entry exits 2 before any yt-dlp call"
new_case entry-formats-bad
: >"$case_dir/model.bin"
msg=""
for v in txt,mp3 txt,,srt srt, 'txt, srt' '*'; do
  YT_WHISPER_OUTPUT_FORMATS="$v" run_entry "$URL"
  rc=$?
  (( rc == 2 )) && grep -q "^YT_WHISPER_OUTPUT_FORMATS: unknown format '" "$case_dir/stderr" || msg+="'$v': rc=$rc $(<$case_dir/stderr); "
done
if [[ -n "$msg" ]]; then bad "$msg"
elif [[ -s "$STUB_LOG" || -e "$case_dir/out/audio" ]]; then bad "work done"
else ok; fi

# lang_code SCRIPT NORM: the language list, normaliser NORM and
# whisper_lang_ok of SCRIPT, cut out of it, plus a loop that prints
# "input|normalised|supported" for each argument.
lang_code() {
  sed -n "/^$2() {\$/,/^}\$/p; /^whisper_langs=\"/,/\"\$/p; /^whisper_lang_ok() {\$/,/^}\$/p" "$1"
  print -r -- 'for i in "$@"; do n="$('"$2"' "$i")"; if whisper_lang_ok "$n"; then s=1; else s=0; fi; printf "%s|%s|%s\n" "$i" "$n" "$s"; done'
}
# lang_inputs SCRIPT NORM: every code in the list and every case pattern of NORM.
lang_inputs() {
  sed -n '/^whisper_langs="/,/"$/p' "$1" | tr -d '"' | sed 's/^whisper_langs=//' | tr -s ' ' '\n'
  sed -n "/^$2() {\$/,/^}\$/s/^ *\\([^ ()]*\\)).*/\\1/p" "$1" | tr '|' '\n' | grep -vx -e '\*' -e '""'
}

current="wrapper and entrypoint: the same language list and normalisation"
new_case lang-drift
inputs=(${(f)"$( { lang_inputs "$ROOT_DIR/yt-whisper-docker" norm_lang; lang_inputs "$ROOT_DIR/yt-whisper" normalize_lang; } | grep . | sort -u)"})
inputs+=("" NA EN en-US en_GB pt-BR zh-Hans Fil IW 123 zxx)
lang_code "$ROOT_DIR/yt-whisper-docker" norm_lang >"$case_dir/lang.zsh"
lang_code "$ROOT_DIR/yt-whisper" normalize_lang >"$case_dir/lang.sh"
zout="$(zsh "$case_dir/lang.zsh" "${inputs[@]}")"
sout="$("$TEST_SH" "$case_dir/lang.sh" "${inputs[@]}")"
if (( ${#inputs} < 110 )); then bad "only ${#inputs} inputs extracted"
elif [[ "$(print -r -- "$zout" | wc -l)" != ${#inputs} ]]; then bad "wrapper code did not run: $zout"
elif [[ "$zout" != "$sout" ]]; then bad "$(diff <(print -r -- "$zout") <(print -r -- "$sout"))"
elif [[ "$(print -r -- "$zout" | grep -c '|1$')" -lt 99 ]]; then bad "allow-list check broken: $zout"
else ok; fi

current="wrapper: the download keeps the format YouTube serves and the container decodes it"
new_case wrapper-webm
STUB_EXT=webm YT_WHISPER_KEEP_TEMP=1 run_wrapper cpu "$URL"
rc=$?
dl="$(grep -a 'after_move' "$STUB_LOG" | grep -av -- '--download-sections' | tr '\0' ' ')"
o="$case_dir/out"
if (( rc != 0 )); then bad "rc=$rc $(<$case_dir/stderr)"
elif [[ " $dl " == *" -x "* || " $dl " == *" --audio-format "* || " $dl " == *" --audio-quality "* ]]; then bad "host extraction asked for: $dl"
elif ! grep -qx 'REL=audio/Test_Title-abc123.webm' "$STUB_DOCKER_LOG"; then bad "$(<$STUB_DOCKER_LOG)"
elif [[ "$(cd "$o" && find audio wav transcripts -type f | sort)" != $'audio/Test_Title-abc123.webm\ntranscripts/Test_Title-abc123.srt\ntranscripts/Test_Title-abc123.txt\nwav/Test_Title-abc123.wav' ]]; then bad "files: $(cd "$o" && find audio wav transcripts -type f)"
elif ! grep -qx "$o/transcripts/Test_Title-abc123.txt" "$case_dir/stdout"; then bad "$(<$case_dir/stdout)"
else ok; fi

current="wrapper: ffmpeg messages of the transcription container go to the run log, not the terminal"
new_case wrapper-ffmpeg-stderr
STUB_FFMPEG_STDERR='[opus @ 0x0] Error parsing Opus packet header.' run_wrapper cpu "$URL"
rc=$?
log="$case_dir/out/logs/Test_Title-abc123.log"
if (( rc != 0 )); then bad "rc=$rc $(<$case_dir/stderr)"
elif grep -q 'Error parsing Opus' "$case_dir/stderr"; then bad "on the terminal: $(<$case_dir/stderr)"
elif ! grep -qx '\[opus @ 0x0\] Error parsing Opus packet header.' "$log"; then bad "not in the log: $(<$log)"
elif ! grep -qx 'whisper_backend_init_gpu: using Vulkan0 backend' "$log"; then bad "whisper output lost: $(<$log)"
else ok; fi

current="wrapper and entrypoint: SIGPIPE on stdout removes the cookie copy and exits 141"
new_case sigpipe
: >"$case_dir/model.bin"
print -r -- "# Netscape HTTP Cookie File" >"$case_dir/cookies.txt"
mkdir -p "$case_dir/tmp"
# stdout is a pipe whose reader has quit: the first result line raises SIGPIPE.
(
  coproc true
  wait $!
  YT_WHISPER_COOKIES="$case_dir/cookies.txt" YT_WHISPER_OUTPUT_DIR="$case_dir/out" "$ROOT_DIR/yt-whisper-docker" cpu "$URL" >&p 2>"$case_dir/stderr"
  print -r -- $? >"$case_dir/rc-wrapper"
  TMPDIR="$case_dir/tmp" YT_WHISPER_COOKIES="$case_dir/cookies.txt" YT_WHISPER_OUTPUT_DIR="$case_dir/out-entry" YT_WHISPER_MODEL_FILE="$case_dir/model.bin" "$TEST_SH" "$ROOT_DIR/yt-whisper" "$URL" >&p 2>>"$case_dir/stderr"
  print -r -- $? >"$case_dir/rc-entry"
)
left=("$case_dir"/out/.yt-whisper-*(DN) "$case_dir"/tmp/*(DN))
if [[ "$(<$case_dir/rc-wrapper)" != 141 || "$(<$case_dir/rc-entry)" != 141 ]]; then bad "rc wrapper=$(<$case_dir/rc-wrapper) entrypoint=$(<$case_dir/rc-entry) $(<$case_dir/stderr)"
elif (( ${#left} )); then bad "left: ${left[*]}"
else ok; fi

current="wrapper and entrypoint: an output dir and cookie file whose names start with - are paths"
new_case dash-paths
: >"$case_dir/model.bin"
print -r -- "# Netscape HTTP Cookie File" >"$case_dir/-c.txt"
(
  cd "$case_dir" || exit 1
  YT_WHISPER_COOKIES=-c.txt YT_WHISPER_OUTPUT_DIR=-w "$ROOT_DIR/yt-whisper-docker" cpu "$URL" >"$case_dir/stdout" 2>"$case_dir/stderr"
  print -r -- $? >"$case_dir/rc-wrapper"
  YT_WHISPER_COOKIES=-c.txt YT_WHISPER_OUTPUT_DIR=-e YT_WHISPER_MODEL_FILE="$case_dir/model.bin" "$TEST_SH" "$ROOT_DIR/yt-whisper" "$URL" >"$case_dir/stdout-entry" 2>>"$case_dir/stderr"
  print -r -- $? >"$case_dir/rc-entry"
)
if [[ "$(<$case_dir/rc-wrapper)" != 0 || "$(<$case_dir/rc-entry)" != 0 ]]; then bad "rc wrapper=$(<$case_dir/rc-wrapper) entrypoint=$(<$case_dir/rc-entry) $(<$case_dir/stderr)"
elif [[ ! -f "$case_dir/-w/transcripts/Test_Title-abc123.txt" || ! -f "$case_dir/-e/transcripts/Test_Title-abc123.txt" ]]; then bad "transcripts: $(cd "$case_dir" && find . -name '*.txt')"
else ok; fi

current="wrapper: a failing realpath stops the run before any work"
new_case wrapper-realpath-fail
mkdir -p "$case_dir/bin"
print -r -- $'#!/bin/sh\necho "realpath stub: failed" >&2\nexit 1' >"$case_dir/bin/realpath"; chmod +x "$case_dir/bin/realpath"
PATH="$case_dir/bin:$PATH" run_wrapper cpu "$URL"
rc=$?
# Before the fix the run went on with an empty output dir: mkdir /audio ...
if (( rc != 1 )); then bad "rc=$rc $(<$case_dir/stderr)"
elif [[ "$(<$case_dir/stderr)" != "realpath stub: failed" ]]; then bad "went on: $(<$case_dir/stderr)"
elif [[ -s "$STUB_LOG" || -s "$STUB_DOCKER_LOG" ]]; then bad "work done: $(<$case_dir/stderr)"
else ok; fi

current="entrypoint: two runs in the same second write separate logs"
new_case entry-log-same-second
: >"$case_dir/model.bin"
mkdir -p "$case_dir/bin"
print -r -- $'#!/bin/sh\necho 20310102-030405' >"$case_dir/bin/date"; chmod +x "$case_dir/bin/date"
PATH="$case_dir/bin:$PATH" run_entry "$URL"
rc=$?
log1="$(tail -1 "$case_dir/stdout")"
cp -- "$log1" "$case_dir/log1" 2>/dev/null
PATH="$case_dir/bin:$PATH" STUB_LANG=de run_entry "$URL"
rc2=$?
log2="$(tail -1 "$case_dir/stdout")"
o="$case_dir/out/logs"
if (( rc != 0 || rc2 != 0 )); then bad "rc=$rc rc2=$rc2 $(<$case_dir/stderr)"
elif [[ "$log1" != "$o/yt-whisper-20310102-030405.log" || "$log2" != "$o/yt-whisper-20310102-030405-1.log" ]]; then bad "logs: $log1 $log2"
elif ! cmp -s "$log1" "$case_dir/log1"; then bad "the second run wrote into the first log"
elif ! grep -qx 'DETECTED_LANGUAGE=de' "$log2"; then bad "second log: $(<$log2)"
else ok; fi

current="images: both Dockerfiles run as nobody with a writable yt-dlp cache"
msg=""
for f in Dockerfile Dockerfile.nvidia; do
  # USER must be set in the final stage, after the last FROM.
  last_user="$(awk '/^FROM /{u=""} /^USER /{u=$0} END{print u}' "$ROOT_DIR/$f")"
  [[ "$last_user" == "USER 65534:65534" ]] || msg+="$f: final stage user '$last_user'; "
  grep -qx 'ENV XDG_CACHE_HOME=/tmp/.cache' "$ROOT_DIR/$f" || msg+="$f: no XDG_CACHE_HOME under /tmp; "
done
if grep '^ *docker run ' "$ROOT_DIR/README.md" | grep -vqF -- '--user "$(id -u):$(id -g)"'; then msg+="README docker run without --user; "; fi
if [[ -n "$msg" ]]; then bad "$msg"; else ok; fi

print -r -- "passed=$pass failed=$fail"
(( fail == 0 ))
