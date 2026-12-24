# hevc_encode_videotoolbox_stereo_v5.sh

[Back to the script list](../README.md) | [Script](../hevc_encode_videotoolbox_stereo_v5.sh)

Re-encodes video files to HEVC (H.265) using your computer's **hardware** video
encoder, so large files convert quickly. Audio is transcoded to AAC (stereo
downmix, or the original channel layout where that makes sense), subtitles and
chapters can be kept, and an optional VMAF check scores how close the result is
to the source.

It was written for macOS and Apple's VideoToolbox encoder. Support for other
vendors' hardware encoders has been added but **has not been tested yet**
(see below).

## Requirements

- `ffmpeg` and `ffprobe` on your `PATH` (for example `brew install ffmpeg` on
  macOS), with a hardware HEVC encoder that works on your machine
- `python3`, `bc` and `awk`
- For the optional VMAF check (`-V` or `-i`): an ffmpeg built with `libvmaf`
  and [`VMAF_compare_files.sh`](VMAF_compare_files.md) in the same folder as
  this script. If either is missing the script warns and skips the check

The script checks for the tools it needs at startup and stops with an install
hint if one is missing.

## Hardware encoders

| `-E` value | ffmpeg encoder | Hardware | Status |
|---|---|---|---|
| `videotoolbox` | `hevc_videotoolbox` | Apple (Apple silicon, and Macs with a hardware HEVC encoder) | Tested |
| `nvenc` | `hevc_nvenc` | NVIDIA GPUs | **Untested** |
| `qsv` | `hevc_qsv` | Intel Quick Sync | **Untested** |
| `amf` | `hevc_amf` | AMD GPUs | **Untested** |
| `software` | `libx265` | CPU only | Tested, but very slow |

> **The NVIDIA, Intel and AMD paths are as-yet untested on real hardware.** They
> use the same command shape as the Apple one and have been exercised only with
> a stand-in encoder, so treat their output as experimental: check the result
> and please report problems. The script prints a reminder whenever it uses one.
> Linux VAAPI is not supported, because it needs extra device and filter setup.

### How the encoder is chosen

An encoder being listed by `ffmpeg -encoders` does not mean it works (the GPU or
driver may be missing), so the script test-encodes a tiny clip with each
candidate.

- **`-E name`** uses exactly that encoder. If it cannot start, the script stops
  with an error; it never quietly switches to another one.
- **No `-E`**: the script tries each hardware encoder. If one works it is used.
  If several work, you are asked which to use (Enter picks the first); with `-s`
  the first one is used and the others are mentioned.
- **No hardware encoder works**: the script explains why and, because software
  encoding is far slower, **does not switch to it automatically**. When run
  interactively it warns about the speed and asks whether to use `libx265`
  instead (default: no). With `-s` it stops and tells you to re-run with `-S`.
- **`-S`** (same as `-E software`) is how you choose software encoding on
  purpose. Expect it to run slower than real time on long videos.

Intel Macs: many older ones have no hardware HEVC encoder, in which case
VideoToolbox fails the test and you get the "no hardware" path above.

## Usage

```sh
./hevc_encode_videotoolbox_stereo_v5.sh [options] input_file [input_file...]
```

Run with no arguments for the full option list. The main ones:

| Option | Meaning |
|---|---|
| `-b bitrate` | Video bitrate (default `6000k`) |
| `-E encoder` | `videotoolbox`, `nvenc`, `qsv`, `amf` or `software` (default: detect) |
| `-S` | Use software encoding (`libx265`); slow |
| `-s` | Silent mode: skip the review and menu and encode immediately |
| `-i` | Show the plan, then proceed or change settings; runs the VMAF check afterwards |
| `-V` | After encoding, run a quick VMAF check of source against output |
| `-o dir` | Output folder (default: next to each input; created if needed) |
| `-t WxH` / `-r` | Scale to fit within a size (default `1920x1080`) / keep original resolution |
| `-O mp4\|mkv` | Output container (default `mp4`) |
| `-a`, `-x` | Choose the audio track / subtitle track (`all` for every one) |
| `-c` | Keep chapter marks |
| `-p` | Copy compatible streams instead of re-encoding them |
| `-2` / `-m` | Force stereo downmix / keep the original channel layout |
| `-K` | Blu-ray preset: MKV, keep chapters, copy audio and subtitles where possible |
| `-d`, `-D n` | Split the output into pieces of `n` seconds (or `3000f` frames) |
| `-f "args"` | Extra ffmpeg arguments |

Examples:

```sh
./hevc_encode_videotoolbox_stereo_v5.sh movie.mkv
./hevc_encode_videotoolbox_stereo_v5.sh -s -b 4000k -o ./out movie.mkv
./hevc_encode_videotoolbox_stereo_v5.sh -E nvenc -b 8000k movie.mkv   # untested encoder
./hevc_encode_videotoolbox_stereo_v5.sh -S -s clip.mov                # software, slow
```

## Output

Files are named `<name>.<ext>`. If the output container is the same as the
input's, `-reencoded` is added (`movie-reencoded.mp4`) so the original is never
overwritten. A requested output folder that already exists gets `_1`, `_2`, and
so on.

## The VMAF check

With `-V`, or with `-i` when the video was re-encoded (and not split), the
script runs `VMAF_compare_files.sh` on the source and the new file, using 5
full-resolution stills. In `-i` mode it prints a verdict (93 and up excellent,
85 and up good, 75 and up fair, lower means visible loss) and, below 85, offers
to reopen the settings menu so you can raise the bitrate and try again.

## Notes

- The script starts with `#!/bin/sh` but uses bash features. On macOS that is
  fine; on Linux, run it with `bash` (it has only been used on macOS).
- Start it with its path (`./hevc_encode_videotoolbox_stereo_v5.sh`) rather
  than `sh script`: the settings menu restarts the script by name and needs to
  be able to find it.

## Testing status

Tested on an Apple silicon Mac with Homebrew ffmpeg 8.1: the VideoToolbox
encoder, the software (`libx265`) path, the settings menu, the VMAF check, and
the encoder-selection logic (detecting several encoders, asking which to use,
explicit `-E`, and the "no hardware" warning and prompts).

**Not tested:**

- NVIDIA NVENC, Intel Quick Sync and AMD AMF encoding on real hardware. Their
  selection logic was tried only with a stand-in encoder
- Linux and Windows
- Intel Macs with and without a hardware HEVC encoder (the "no hardware" path
  was simulated, not run on one)
