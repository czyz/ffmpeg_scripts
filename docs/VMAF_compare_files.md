# VMAF_compare_files.sh

[Back to the script list](../README.md) | [Script](../VMAF_compare_files.sh)

Scores how closely an encoded video matches its source using
[VMAF](https://github.com/Netflix/vmaf), Netflix's perceptual quality metric.
Rather than scoring the whole file (which is slow), it samples a handful of
moments spread through the video and compares them.

It is also used by [`hevc_encode_videotoolbox_stereo_v5.sh`](hevc_encode_videotoolbox_stereo_v5.md)
for its optional post-encode quality check, but works fine on its own.

## Requirements

- `ffmpeg` and `ffprobe` on your `PATH`, with the `libvmaf` filter (Homebrew's
  ffmpeg includes it; check with `ffmpeg -filters | grep vmaf`)
- `python3`

The script checks these at startup and stops with a clear message if something
is missing. If it cannot find the VMAF model file in the usual Homebrew or
system locations, set `VMAF_MODEL=/path/to/vmaf_v0.6.1.json`.

## Usage

```sh
./VMAF_compare_files.sh [options] reference distorted [output.csv] [num_moments]
```

- `reference` is the original, `distorted` is the encoded copy
- `output.csv` is optional; the default is `<distorted name>_vmaf.csv` next to
  the encoded file
- `num_moments` is how many points to sample (default 5). If the third argument
  is just a number it is treated as `num_moments`

| Option | Meaning |
|---|---|
| `-s` | Stills mode (default): compare one full-resolution frame per moment |
| `-S seconds` | Segments mode: compare short clips of this length instead |
| `-k` | Keep the temporary stills or segments (opens the folder in Finder on macOS) |
| `-t dir` | Use this folder for temporary files |
| `-F` | Frame-accurate seeking (slower); the default seeks to keyframes |
| `-q` | Quiet, minimal output |
| `-h` | Show the usage summary |

Examples:

```sh
./VMAF_compare_files.sh source.mkv encoded.mp4 vmaf_report.csv 10
./VMAF_compare_files.sh -S 2 source.mkv encoded.mp4 vmaf_report.csv 5
```

## Output

- A CSV with one row per sampled moment: moment number, timestamp, VMAF score,
  status and the files compared
- A `<name>_vmaf_sources.csv` next to it, recording details of the two files
- A `VMAF_SUMMARY` line on the terminal with the overall result

Moments that are essentially blank (very dark or very bright and flat) are
skipped, since they would score meaninglessly well. Sampling stays within the
5% to 95% range of the video to avoid fades at either end.

## Reading the scores

| Score | Roughly means |
|---|---|
| 93 and up | Excellent: hard to tell from the source |
| 85 to 93 | Good |
| 75 to 85 | Fair: some visible loss |
| Under 75 | Strong visible loss |

These are rules of thumb, and a score depends on the content. Use them to
compare bitrates or settings against each other.

## Testing status

Tested on an Apple silicon Mac with Homebrew ffmpeg 8.1 (which includes
`libvmaf`), including its use by `hevc_encode_videotoolbox_stereo_v5.sh`, the
missing-`libvmaf` message, and both stills and segments modes. Not tested on
Linux or Windows, or with ffmpeg builds that keep the VMAF model file in
unusual places (use `VMAF_MODEL` for those).
