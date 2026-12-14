> 🏠 **Home:** [git.digtvbg.com/ivangotoy/yt-whisper-docker](https://git.digtvbg.com/ivangotoy/yt-whisper-docker)\
> 🔄 **Mirror:** [github.com/ivangotoy/yt-whisper-docker](https://github.com/ivangotoy/yt-whisper-docker) (read-only)

# yt-whisper-docker

YouTube audio transcription with host `yt-dlp`, Docker, `ffmpeg`, and `whisper.cpp`.

The host wrapper downloads YouTube audio with host `yt-dlp`, including browser-cookie support, then runs Docker only for WAV conversion and transcription with the selected `whisper.cpp` backend.

## Images

Default local image names:

- `yt-whisper-docker:cpu` - CPU backend
- `yt-whisper-docker:amd` - Vulkan backend for AMD / Mesa / `/dev/dri`
- `yt-whisper-docker:nvidia` - CUDA backend for NVIDIA

Optional registry builds are supported with:

    REGISTRY=registry.example.com ./scripts/build.sh amd

## Requirements

- Linux or WSL2
- Docker with Buildx
- `yt-dlp` installed on the host
- `ffmpeg` installed on the host: the wrapper's `yt-dlp` uses it to cut the 30 s clip for whisper's language detection and for its own fixups of some downloads. The full download is decoded by the `ffmpeg` in the image
- For AMD / Vulkan: `/dev/dri` (the wrapper adds the owning group of each `/dev/dri` node to the container, because `--user` drops supplementary groups)
- For NVIDIA / CUDA: NVIDIA driver and NVIDIA Container Toolkit

## Build

Build CPU:

    ./scripts/build.sh cpu

Build AMD / Vulkan:

    ./scripts/build.sh amd

Build NVIDIA / CUDA:

    ./scripts/build.sh nvidia

Build all three serially:

    ./scripts/build.sh all

Useful build variables:

| Variable | Default | Used by |
| --- | --- | --- |
| `REGISTRY` | empty | all |
| `IMAGE_NAME` | `yt-whisper-docker` | all |
| `UBUNTU_IMAGE` | `ubuntu:26.04` pinned by digest | cpu, amd (base image, for example a local mirror; when set, used as given) |
| `UBUNTU_VERSION` | `26.04` | nvidia (`nvidia/cuda` tag suffix; when it or `CUDA_VERSION` is set, the `nvidia/cuda` tags are used without the digest pins) |
| `CUDA_VERSION` | `13.3.0` | nvidia |
| `WHISPER_CPP_REF` | pinned commit `5922450fbce1` | all |
| `YT_DLP_URL` | pinned yt-dlp nightly `2026.11.04.232659` `yt-dlp_linux` | all |
| `YT_DLP_SHA256` | sha256 of the pinned yt-dlp | all |
| `YT_WHISPER_MODEL_SHA256` | sha256 of `ggml-large-v3.bin`; empty for any other model unless set | all |
| `YT_WHISPER_MODEL` | `large-v3` | all |
| `BUILD_JOBS` | `nproc` | cpu, amd |
| `NVIDIA_BUILD_JOBS` | `24` | nvidia |
| `CMAKE_CUDA_ARCHITECTURES` | `75;80;86;90` | nvidia |

The base images (`ubuntu:26.04`, `nvidia/cuda:13.3.0-devel-ubuntu26.04` and `nvidia/cuda:13.3.0-runtime-ubuntu26.04`) are pinned by their multi-arch digest, and whisper.cpp, yt-dlp and the model are pinned for reproducible builds; the yt-dlp binary and the model are checked against their sha256. An empty `*_SHA256` skips that check. To build from the latest versions instead:

    WHISPER_CPP_REF=master \
    YT_DLP_URL=https://github.com/yt-dlp/yt-dlp-nightly-builds/releases/latest/download/yt-dlp_linux YT_DLP_SHA256= \
    ./scripts/build.sh amd

To move the pins to the latest whisper.cpp `master` commit, the newest yt-dlp nightly (with its sha256) and the current digests of the base image tags, run the following, review `git diff`, then build. It rewrites the `ARG` defaults in both Dockerfiles and the values quoted above; the model pin and the base image tags stay. It takes the yt-dlp sha256 from the release's `SHA2-256SUMS` only after `gpg` has verified `SHA2-256SUMS.sig` with the yt-dlp release key (fetched from the yt-dlp repository and checked against the primary key fingerprint `AC0CBBE6848D6A873464AF4E57CF65933B5A7581` pinned in the script, in a temporary keyring); any failed step writes no file. It needs `git`, `curl`, `gpg` and `docker buildx`.

    ./scripts/update-pins.sh

## Run

Run CPU:

    ./scripts/run.sh cpu 'https://www.youtube.com/watch?v=VIDEO_ID'

Run AMD / Vulkan:

    ./scripts/run.sh amd 'https://www.youtube.com/watch?v=VIDEO_ID'

Run NVIDIA / CUDA:

    ./scripts/run.sh nvidia 'https://www.youtube.com/watch?v=VIDEO_ID'

`./scripts/run.sh --help` (or `-h`) prints the usage and every variable the wrapper reads, and exits 0.

Use a custom image tag:

    YT_WHISPER_IMAGE=registry.example.com/yt-whisper-docker:amd ./scripts/run.sh amd URL

The wrapper checks the image before downloading: a tag that is neither local nor pullable exits 1 without downloading anything.

The wrapper runs its containers with `--network none`: they only convert and transcribe the downloaded file in the mounted output directory, so an image given in `YT_WHISPER_IMAGE` must not need the network at run time.

## Cookies

The normal workflow uses host `yt-dlp`, so browser cookies stay on the host and are not baked into images.

Use a cookies file:

    YT_WHISPER_COOKIES="$HOME/Downloads/www.youtube.com_cookies.txt" ./scripts/run.sh amd URL

The wrapper passes `yt-dlp` a mode 600 temporary copy of that file (created with `mktemp` in the output directory, never in `/tmp`, removed as soon as the download ends, before the transcription container starts, and on exit or interrupt; the language detection container mounts only its clip's directory and never sees it), so `yt-dlp` does not rewrite the original export.

Use browser cookies:

    YT_WHISPER_COOKIES_FROM_BROWSER=firefox ./scripts/run.sh cpu URL
    YT_WHISPER_COOKIES_FROM_BROWSER=chrome ./scripts/run.sh cpu URL
    YT_WHISPER_COOKIES_FROM_BROWSER='chromium:/home/user/.config/chromium/Default' ./scripts/run.sh amd URL

If no cookie variable is set, the wrapper tries common local browser profiles automatically: the `Default` profile of Thorium, Chrome, Chromium, Brave, Edge and Vivaldi under `~/.config`, and every Firefox profile under `~/.mozilla`, `$XDG_CONFIG_HOME/mozilla` (default `~/.config/mozilla`), Flatpak's `~/.var/app/org.mozilla.firefox` and Snap's `~/snap/firefox/common/.mozilla`.

## Runtime variables

| Variable | Default | Purpose |
| --- | --- | --- |
| `YT_WHISPER_OUTPUT_DIR` | `./output` | Host output directory |
| `YT_WHISPER_LANG` | auto-detected | Force language, for example `bg`, `en`, `de`; a code whisper.cpp does not support exits with 2 before the download. An auto-detected code whisper.cpp does not support falls back to whisper's own detection (`auto`) |
| `YT_WHISPER_TRANSLATE` | `0` | `1` translates the speech to English (`whisper-cli -tr`); the transcript and subtitles are then in English. Any value other than `0` or `1` exits with 2 before the download |
| `YT_WHISPER_OUTPUT_FORMATS` | `txt,srt` | Comma-separated transcript formats from `txt`, `srt`, `vtt`, `json`, `csv`, `lrc` (`whisper-cli -otxt`, `-osrt`, `-ovtt`, `-oj`, `-ocsv`, `-olrc`); `txt` is always written. An unknown or empty entry exits with 2 before the download |
| `YT_WHISPER_THREADS` | `nproc` inside the container | Inference threads passed to `whisper-cli -t` |
| `YT_WHISPER_MAX_CONTEXT` | `0` | Value passed to `whisper-cli -mc` |
| `YT_WHISPER_KEEP_TEMP` | `0` | Keep downloaded audio and WAV when set to `1` |
| `YT_WHISPER_YTDLP_FORMAT` | `bestaudio/best` | Host `yt-dlp` format selector |
| `YT_WHISPER_ALLOW_LANG_MISMATCH` | `0` | Allow forced language mismatch when set to `1`. When the video metadata has no language or the metadata probe fails, the guard uses the language whisper detects on the first 30 s of audio (`LANGUAGE_SOURCE=whisper`; a failed detection exits 1 before the download), and `1` skips that detection |
| `YT_WHISPER_REQUIRE_GPU` | `1` for NVIDIA check | Require CUDA log verification for NVIDIA wrapper runs |
| `YT_WHISPER_IMAGE` | `yt-whisper-docker:BACKEND` | Image used by the wrapper |
| `YT_WHISPER_MODEL_FILE` | `/models/MODEL/ggml-MODEL.bin`, where `MODEL` is the image build value of `YT_WHISPER_MODEL` (default `large-v3`) | Override model path inside the container |

## Output

Default output directory:

    ./output

Generated paths:

    audio/
    wav/
    transcripts/
    logs/

By default, downloaded audio and temporary WAV are deleted after successful transcription. Use `YT_WHISPER_KEEP_TEMP=1` to keep them. The wrapper keeps the download in the format YouTube serves for `YT_WHISPER_YTDLP_FORMAT` (often `.webm` or `.m4a`, a video file when only `best` matches); the container's `ffmpeg` decodes it to the WAV. The messages of that `ffmpeg` (for example `Error parsing Opus packet header.` on some YouTube opus streams) go to the run log in `logs/`, before whisper's output, not to the terminal.

During the download `yt-dlp` keeps `.part` and fragment files in a per-run `audio/.yt-whisper-tmp.*` directory and moves only the finished file into `audio/`. The 30 s clip and WAV of a whisper language detection live in such a directory too. That directory is removed when the download or detection ends, fails or is interrupted.

`transcripts/` holds `TITLE-ID.txt` (always) and one file per other format in `YT_WHISPER_OUTPUT_FORMATS` (`.srt` by default; `.vtt`, `.json`, `.csv`, `.lrc` when asked for). A run first removes the transcripts of all six formats left for the same video by an earlier run.

Errors go to stderr; the `READY_*` result lines go to stdout: `READY_TEXT_FILE`, `READY_SRT_FILE`, then `READY_VTT_FILE`, `READY_JSON_FILE`, `READY_CSV_FILE`, `READY_LRC_FILE` for the formats asked for (in this order, `READY_SRT_FILE` only when `srt` is asked for), and `READY_LOG_FILE`, each followed by the path on the next line.

Each run uses a uniquely named container (`yt-whisper-PID-RANDOM`). On Ctrl-C, `SIGTERM` or `SIGHUP` the wrapper kills that container, deletes the downloaded audio and partial WAV (unless `YT_WHISPER_KEEP_TEMP=1`), and exits with 130, 143 or 129. A `SIGPIPE` (stdout closed, for example a reader that quit early) gets the same cleanup and exit status 141.

## Troubleshooting

Every message below goes to stderr; `--help` lists all variables.

- `downloaded audio not found`, or `language detection failed: clip download`, usually after a yt-dlp error such as "Sign in to confirm you're not a bot": YouTube refused the download. Pass the cookies of a browser that is signed in to YouTube (`YT_WHISPER_COOKIES_FROM_BROWSER=firefox`, or a cookie file in `YT_WHISPER_COOKIES`) and update the host `yt-dlp`. The `COOKIE_SOURCE=` line shows which cookies the wrapper used (`none` when no browser profile worked).
- `image not found locally and could not be pulled`: build the image (`./scripts/build.sh BACKEND`) or point `YT_WHISPER_IMAGE` at an existing one.
- `/dev/dri not found` (amd): the host has no DRM device; use the `cpu` backend or pass the GPU to this machine or VM.
- `AMD/Vulkan backend was not verified in whisper log`: whisper.cpp found no Vulkan device or failed to start it. The lines printed after the message come from the whisper log; check that the host user can open `/dev/dri/renderD*` and that the Mesa Vulkan driver supports the GPU.
- `NVIDIA/CUDA backend was not verified in whisper log`: the container did not get a CUDA device; check the NVIDIA driver and the NVIDIA Container Toolkit. `YT_WHISPER_REQUIRE_GPU=0` accepts a run that fell back to the CPU.
- `language mismatch: detected=X requested=Y`: the language forced with `YT_WHISPER_LANG` differs from the video metadata or from whisper's detection. Fix `YT_WHISPER_LANG`, or set `YT_WHISPER_ALLOW_LANG_MISMATCH=1` to transcribe anyway (this also skips the whisper detection).
- `YT_WHISPER_LANG not supported by whisper.cpp`, `YT_WHISPER_TRANSLATE must be 0 or 1`, `YT_WHISPER_OUTPUT_FORMATS: unknown format`: a variable has a value the scripts do not accept; they exit with 2 before any download.
- Permission errors in the output directory: the image runs as `nobody`, so a direct `docker run` needs `--user "$(id -u):$(id -g)"`, and files that older root images left behind need a one-time `sudo chown -R "$(id -u):$(id -g)"` of the output directory.

## Direct image use

The image entrypoint `yt-whisper URL` runs the whole pipeline inside the container, including the download with the image's own `yt-dlp`:

    docker run --rm --user "$(id -u):$(id -g)" --device /dev/dri --group-add "$(stat -c %g /dev/dri/renderD128)" -v "$PWD/output:/out" yt-whisper-docker:amd 'https://www.youtube.com/watch?v=VIDEO_ID'

`docker run --rm yt-whisper-docker:amd --help` prints the entrypoint's usage and variables.

The image runs as `nobody` (uid 65534), not root; `--user` runs it as the caller, so the files in `/out` belong to the caller. Output directories written by earlier root images hold root-owned files: `sudo chown -R "$(id -u):$(id -g)"` them once, or a re-run cannot replace them.

It writes to `/out` (`YT_WHISPER_OUTPUT_DIR`) and reads `YT_WHISPER_LANG`, `YT_WHISPER_THREADS`, `YT_WHISPER_MAX_CONTEXT`, `YT_WHISPER_KEEP_TEMP`, `YT_WHISPER_ALLOW_LANG_MISMATCH` (the same guard as the wrapper's, whisper detection included), `YT_WHISPER_MODEL` (default the image build value; selects `/models/MODEL/ggml-MODEL.bin`), `YT_WHISPER_MODEL_FILE` (overrides that path), `YT_WHISPER_NO_GPU` (`1` adds `-ng`), `YT_WHISPER_TRANSLATE` (`1` translates to English with `-tr`), `YT_WHISPER_OUTPUT_FORMATS` (as for the wrapper), `YT_WHISPER_YTDLP_FORMAT` (default `ba[ext=m4a]/ba`), `YT_WHISPER_COOKIES` (a cookie file path inside the container), `YT_WHISPER_COOKIES_FROM_BROWSER` and `YT_WHISPER_PROBE_ONLY` (`1` prints the detected language and exits; a video without language metadata gets its language from whisper on the first 30 s of audio, `LANGUAGE_SOURCE=whisper`; a failed language probe or detection exits 1). Each run writes a timestamped log of its own under `logs/` (`yt-whisper-YYYYmmdd-HHMMSS.log`; a run that starts in the same second as another one with the same output directory gets `-1`, `-2`, ... before `.log`). On `SIGINT`, `SIGTERM`, `SIGHUP` or `SIGPIPE` it deletes the downloaded audio and partial WAV (unless `YT_WHISPER_KEEP_TEMP=1`) and the cookie copy and exits with 130, 143, 129 or 141.

## Tests

    ./tests/run.sh

The tests run offline: `yt-dlp`, `docker`, `ffmpeg` and `whisper-cli` are replaced by stubs, so no network, image or GPU is needed. They need `zsh`, `sh` and `setsid`. `scripts/update-pins.sh` is tested with stubbed `curl`, `gpg`, `gpgconf`, `git` and `docker` on a copy of the files it rewrites.
