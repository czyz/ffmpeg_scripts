# dnxhd_converter.sh

[Back to the script list](../README.md) | [Script](../dnxhd_converter.sh)

Converts media for Avid Media Composer: video becomes 1080p DNxHD (DNxHD 115
by default) and audio becomes 24-bit, 48 kHz PCM. The output is a MOV file, or
with `-A`, OP-Atom MXF files like the ones Media Composer keeps in its
`Avid MediaFiles` folders. With `-A` it can also convert audio-only files
such as production sound WAVs.

## Requirements

- `ffmpeg` and `ffprobe` on your `PATH` (for example `brew install ffmpeg` on
  macOS), with the `dnxhd` encoder and, for `-A`, the `mxf_opatom` muxer.
  Standard builds have both.

The script checks for these at startup and stops with a message if one is
missing. Run it with `-h`, or with no arguments, for the help text.

## Usage

```sh
./dnxhd_converter.sh [options] input_file [input_file ...]
```

| Option | Meaning |
|---|---|
| `-b mbps` | DNxHD bitrate (default `115`). Valid: 36, 45, 75, 90, 115, 120, 145, 175, 185, 220, 240, 365, 440 |
| `-10` | 10-bit instead of 8-bit (DNxHD 175X, 185X, 365X, 440X). Only with `-b` 175, 185, 365 or 440 |
| `-A` | Write OP-Atom MXF instead of MOV (untested in Media Composer, see below) |
| `-2` | Audio: stereo mix of the first audio track (the default for MOV) |
| `-m` | Audio: keep every channel of every audio track (the default for `-A`) |
| `-R rate` | Edit rate for audio-only inputs with `-A`: 23.976 (default), 24, 25, 29.97, 30, 50, 59.94 or 60 |
| `-o dir` | Output folder (created if needed). Default: next to each source file |
| `-h` | Show help |

Common bitrates: 36 for offline or proxy editing, 115 (the default), 175 for
high quality, 220 for the highest 8-bit quality. Other values are rejected
with the list of valid ones.

Examples:

```sh
./dnxhd_converter.sh clip.mov                      # DNxHD 115 MOV
./dnxhd_converter.sh -b 36 -o ./proxies *.mov      # DNxHD 36 proxies
./dnxhd_converter.sh -b 175 -10 clip.mov           # 10-bit DNxHD 175X
./dnxhd_converter.sh -A clip.mov                   # OP-Atom MXF files
./dnxhd_converter.sh -A -R 25 sound_roll_01.wav    # audio-only OP-Atom at 25 fps
```

## MOV output

`<name>-dnxhd<mbps>.mov`, for example `clip-dnxhd115.mov`. Video is scaled to
fit 1920x1080 and padded (letterboxed or pillarboxed) if the shape differs.
Audio is a stereo mix of the first audio track, or with `-m` every audio track
with its channels unchanged. Files with no video are skipped; use `-A` for
those.

## OP-Atom output (`-A`)

> **Untested in Media Composer.** The files have been checked with ffprobe but
> not yet brought into Media Composer.

OP-Atom allows only one stream per file, and audio files must be mono. So
each input gets a folder, `<name>-dnxhd<mbps>-opatom/` (or `<name>-opatom/`
for audio-only inputs), holding:

- `<name>_V1.mxf`: the DNxHD video, if the input has video
- `<name>_A1.mxf`, `<name>_A2.mxf`, ...: one mono file per audio channel, in
  track order. Stereo gives two files, 5.1 gives six, and four mono tracks
  give four. With `-2`, you get just a left and right file from a stereo mix

This matches how Media Composer itself stores media: 5.1 audio is six mono
files, and the 5.1 grouping is set on the clip's tracks in Media Composer,
not in the media files.

**The files are not linked into one clip.** Media Composer joins media files
into a master clip using an ID stored in each file (the material package
UMID). ffmpeg gives every file its own ID and cannot share one between files,
so Media Composer will most likely show a video-only clip and separate audio
clips. To make lining them up easier, every file gets:

- the same clip name (the source file name)
- the source's start timecode, taken from the video, the container, a
  timecode track, or for WAV files the BWF time reference

so the pieces can be synced, for example with AutoSync by source timecode.
For properly linked clips, convert to MOV and use Media Composer's own
link-and-consolidate or import, or use BBC's
[bmx](https://github.com/bbc/bmx) tools (`raw2bmx -t avid`).

### Audio-only inputs

WAV, AIFF, M4A and other audio files work with `-A` (cover art in audio files
is ignored). Avid audio media needs an edit rate, which normally comes from
the video; for audio-only inputs it comes from `-R`, so set that to your
project's frame rate. A WAV's BWF time reference (samples since midnight) is
turned into a start timecode at that rate.

## Notes

- Audio is always resampled to 48 kHz, as OP-Atom requires.
- Timecode is written as non-drop-frame.
- Each source file is converted in a single ffmpeg pass, even when it
  produces several MXF files.
