# Codebook_filmstrip.sh

[Back to the script list](../README.md) | [Script](../Codebook_filmstrip.sh)

Makes a "filmstrip" contact sheet: a single JPEG containing 4 frames sampled at
evenly spaced points through a clip, tiled side by side in one row.

## Requirements

- `ffmpeg` and `ffprobe` on your `PATH` (for example `brew install ffmpeg` on macOS)

## Usage

```sh
./Codebook_filmstrip.sh input_file output_directory resolution shot_name
```

| Argument | Meaning |
|---|---|
| `input_file` | The video to sample |
| `output_directory` | An existing, writable folder to put the JPEG in |
| `resolution` | Width of each tile in pixels, for example `480`. The height follows the aspect ratio, so the finished strip is 4 times this wide |
| `shot_name` | Used to name the output file |

Example:

```sh
./Codebook_filmstrip.sh clip.mov ./strips 480 shot_010
```

Run with no arguments to print this usage summary.

## Output

`<shot_name>-strip.jpg` in the output directory. An existing file with the same
name is overwritten.

## How it works

The script reads the clip's video duration with `ffprobe`, then uses ffmpeg's
`select` filter to pick one frame about every quarter of that duration,
scales each to the requested width, and joins the 4 frames with the `tile`
filter.

## Notes

- The script stops with a message if ffmpeg or ffprobe is missing, the input
  file does not exist, the output folder is missing or not writable, or ffmpeg
  fails.
- A burned-in timecode was tried but is not working. The notes at the bottom of
  the script say what it would need (a monospaced font file).
