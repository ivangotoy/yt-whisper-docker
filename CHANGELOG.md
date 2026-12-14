# Changelog

All notable changes to this project are listed here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/). The project has no
releases: every change lands on `main` and is listed under Unreleased.

## [Unreleased]

### Added

- CHANGELOG.md.
- Tests for the usage errors, missing tools, cookie options, YT_WHISPER_KEEP_TEMP, the whisper-cli pass-through variables, YT_WHISPER_REQUIRE_GPU=0, the AMD log check, a missing transcript, probe-only with a metadata language and the exact result lines; the docker stub now runs the wrapper's container scripts with only the -e variables.
- `-h` / `--help` on the wrapper and the image entrypoint: usage, every variable the script reads and the exit statuses on stdout, exit 0, before any other check.
- `YT_WHISPER_TRANSLATE=1` on the wrapper and the image entrypoint: whisper-cli translates the speech to English (`-tr`); a value other than `0` or `1` exits 2 before any download.
- `YT_WHISPER_OUTPUT_FORMATS` (default `txt,srt`) on the wrapper and the image entrypoint: any of `txt`, `srt`, `vtt`, `json`, `csv`, `lrc`, with a `READY_<FORMAT>_FILE` result line for each extra format; `txt` is always written; an unknown or empty entry exits 2 before any download. A run now also removes stale `.vtt`, `.json`, `.csv` and `.lrc` transcripts of the same video.
- A test that runs the language list and normalisation of the wrapper (zsh) and of the image entrypoint (sh) on every code and alias either knows and fails when they differ.
- README troubleshooting section: YouTube bot check and cookies, missing image, GPU backend checks, language guard, rejected values, output directory permissions.

### Changed

- The wrapper no longer asks host `yt-dlp` to extract the audio as m4a (`-x --audio-format m4a --audio-quality 0`): the download keeps the format YouTube serves (for example `.webm`), the container's `ffmpeg` decodes it, and `YT_WHISPER_KEEP_TEMP=1` keeps that file. Host `ffmpeg` is still used for the 30 s language detection clip. The image entrypoint is unchanged.

### Security

- `scripts/update-pins.sh` verifies the yt-dlp `SHA2-256SUMS.sig` with `gpg` against the release key pinned by its primary key fingerprint, in a temporary keyring, before it takes the yt-dlp sha256 from that file; any failed step writes no file. The script now needs `gpg`.

### Fixed

- `scripts/update-pins.sh` left its temporary directory, with the keyring of the signature check, behind when `SIGHUP`, `SIGINT`, `SIGPIPE` or `SIGTERM` ended it; it now removes that directory, stops the keyring's `gpg-agent` and exits with 129, 130, 141 or 143.
- The wrapper printed the messages of the transcription container's `ffmpeg` (for example `Error parsing Opus packet header.` on YouTube opus downloads) to the terminal; they now go to the run log, followed by whisper's output.
- `scripts/update-pins.sh` left an empty `gpg-agent` socket directory (`/run/user/UID/gnupg/d.*`, named after the temporary keyring) behind after every run; its cleanup now also runs `gpgconf --remove-socketdir` for that keyring.
- A `SIGPIPE` (stdout closed before the result lines, for example by a reader that quit) ended the wrapper and the image entrypoint without their cleanup and left the temporary copy of the `YT_WHISPER_COOKIES` file behind (in the output directory for the wrapper, in `TMPDIR` for the entrypoint); both now trap it like `SIGHUP`, `SIGINT` and `SIGTERM` and exit with 141.
- A relative `YT_WHISPER_OUTPUT_DIR` or `YT_WHISPER_COOKIES` whose name starts with `-` was read as a command option: the wrapper's `realpath` failed and the run then used `/audio`, `/wav`, `/transcripts` and `/logs`; the entrypoint's `mkdir` or `cp` failed. Both are now taken as paths, and the wrapper exits 1 if `realpath` fails.
- Two image entrypoint runs that started in the same second with the same output directory wrote into one `logs/yt-whisper-<time>.log` and printed the same `READY_LOG_FILE`; a run now creates its log only if the name is free and otherwise adds `-1`, `-2`, ...
- README said every run writes a `.srt`; with `YT_WHISPER_OUTPUT_FORMATS` it is written only when `srt` is listed (the default).
