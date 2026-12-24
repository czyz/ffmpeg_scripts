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
- Optional, for `-A` only: the [bmx](https://github.com/bbc/bmx) tools
  (`bmxtranswrap` and `raw2bmx`), which make the OP-Atom files link together
  as one clip in Media Composer. See [Installing bmx](#installing-bmx).
- Optional, for `-F` only: Python 3 and the
  [pyaaf2](https://github.com/markreidvfx/pyaaf2) library, which writes AAF
  files. See [Setting up pyaaf2](#setting-up-pyaaf2).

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
| `-X` | With `-A`, don't use bmx even if it is installed |
| `-F` | With `-A`, also write an AAF with one master clip for each input (see below) |
| `--setup-aaf` | Install pyaaf2 for `-F` into a private Python environment, then exit |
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
./dnxhd_converter.sh -A -F clip.mov                # ...plus clip.aaf for a bin
./dnxhd_converter.sh -A -R 25 sound_roll_01.wav    # audio-only OP-Atom at 25 fps
```

## MOV output

`<name>-dnxhd<mbps>.mov`, for example `clip-dnxhd115.mov`. Video is scaled to
fit 1920x1080 and padded (letterboxed or pillarboxed) if the shape differs.
Audio is a stereo mix of the first audio track, or with `-m` every audio track
with its channels unchanged. Files with no video are skipped; use `-A` for
those.

## OP-Atom output (`-A`)

> **Untested in Media Composer.** The files have been checked with ffprobe and
> MXF tools but not yet brought into Media Composer.

OP-Atom allows only one stream per file, and audio files must be mono. So
each input gets a folder, `<name>-dnxhd<mbps>-opatom/` (or `<name>-opatom/`
for audio-only inputs), holding:

- `<name>_v1.mxf`: the DNxHD video, if the input has video
- `<name>_a1.mxf`, `<name>_a2.mxf`, ...: one mono file per audio channel, in
  track order. Stereo gives two files, 5.1 gives six, and four mono tracks
  give four. With `-2`, you get just a left and right file from a stereo mix

(Without bmx the names are upper case: `_V1`, `_A1`, ...)

This matches how Media Composer itself stores media: 5.1 audio is six mono
files, and the 5.1 grouping is set on the clip's tracks in Media Composer,
not in the media files.

Every file gets the same clip name (the source file name) and the source's
start timecode, taken from the video, the container, a timecode track, or for
WAV files the BWF time reference.

### Linking the files into one clip (bmx)

Media Composer joins media files into one master clip using an ID stored in
each file (the material package UMID). ffmpeg gives every file its own ID, so
on its own the files come in as separate clips that you sync by timecode (for
example with AutoSync).

If the [bmx](https://github.com/bbc/bmx) tools are installed, the script uses
them automatically with `-A`: ffmpeg writes a temporary MXF and bmx splits it
into Avid-style OP-Atom files that all share one material package ID, so Media
Composer can link them into a single clip. The video itself is not re-encoded
by bmx. If bmx is missing, the script prints a note with the download link and
falls back to the ffmpeg-only files; if a bmx step fails it warns and does the
same for that file. Use `-X` to skip bmx on purpose.

#### Installing bmx

bmx is not in Homebrew, but there are ready-made downloads on the
[releases page](https://github.com/bbc/bmx/releases) (version 1.6 at the time
of writing). The script needs `bmxtranswrap` and `raw2bmx` on your `PATH`.

**macOS** (Intel or Apple silicon, one universal build):

```sh
curl -L -o bmx.zip https://github.com/bbc/bmx/releases/download/v1.6/bmx-macos-universal-binary-1.6.zip
unzip bmx.zip
sudo cp bmx-macos-universal-binary-1.6/bin/* /usr/local/bin/
bmxtranswrap -h | head -3      # check it runs
```

(Use another folder on your `PATH` if you prefer, such as `~/bin`, and drop
`sudo`.) Downloading with `curl` avoids macOS's quarantine flag. If you
download the zip in a browser and macOS refuses to open the tools, run
`xattr -dr com.apple.quarantine bmx-macos-universal-binary-1.6` on the
unzipped folder, or allow them in System Settings, Privacy & Security.

**Linux:** there are no binaries, so build it from source. See
[`docs/build.md`](https://github.com/bbc/bmx/blob/main/docs/build.md) in the
bmx repository; it is a standard CMake build.

**Windows:** the releases page has a `bmx-win64-binary` zip. This script needs
a Unix shell, so use it from WSL (which would want the Linux build) or Git
Bash with the Windows tools on your `PATH`; neither has been tried.

### AAF files for bins (`-F`)

> **Untested in Media Composer.** The AAFs have been read back with pyaaf2 to
> check their contents, but not yet imported into Media Composer.

With `-F`, each output folder also gets `<name>.aaf`, holding one master clip
named after the source file that references the video and every audio file
(V1, A1, A2, ...). Importing it into a bin should give you a ready-made clip
instead of finding the media yourself. It works with both kinds of output:

- **With bmx**, the files already share one clip ID, and the AAF uses that
  same master clip
- **Without bmx**, the files are separate clips, and the AAF is what joins
  them: it makes one new master clip that points at each file

Each file's location is also stored in the AAF (as the absolute path it was
written to), but Media Composer normally finds media by its ID, not its path.

A suggested way to bring the clips in (untested):

1. Copy the `.mxf` files into a numbered folder in Media Composer's media
   folder on a drive, for example `/Volumes/Media/Avid MediaFiles/MXF/101/`,
   and let Media Composer scan them (it builds its media database there)
2. Import the `.aaf` into a bin (File > Import, or drag it into the bin)

If the AAF fails to write, the script warns and carries on; the MXF files are
not affected.

#### Setting up pyaaf2

`-F` needs the pyaaf2 Python library. The script checks for it before it
converts anything. If it is missing and you are running the script at a
terminal, it asks whether to install it now (`[y/N]`); answer `y` and it sets
pyaaf2 up and carries on with your conversion. If you answer no, or the script
is not running at a terminal (for example from another program), it stops and
prints these steps. You can also set it up ahead of time, once:

```sh
./dnxhd_converter.sh --setup-aaf
```

That creates a private Python environment in
`~/.local/share/ffmpeg_scripts/pyaaf2-venv` and installs pyaaf2 into it. It
needs `python3` (for example `brew install python`) and an internet
connection. Nothing else on your system is changed, and you can remove it by
deleting that folder.

The script looks for pyaaf2 in this order:

1. The Python named by the `AAF_PYTHON` environment variable, if set, for
   example `AAF_PYTHON=~/venvs/aaf/bin/python ./dnxhd_converter.sh -A -F clip.mov`
2. The environment made by `--setup-aaf`
3. `python3` on your `PATH`, if it already has pyaaf2

To do it by hand instead, make any virtual environment, install pyaaf2 into
it, and point `AAF_PYTHON` at it:

```sh
python3 -m venv ~/venvs/aaf
~/venvs/aaf/bin/pip install pyaaf2
export AAF_PYTHON=~/venvs/aaf/bin/python
```

(A plain `pip install pyaaf2` is refused by Homebrew's Python and many Linux
distributions, which is why a virtual environment is used.)

### Audio-only inputs

WAV, AIFF, M4A and other audio files work with `-A` (cover art in audio files
is ignored). Avid audio media needs an edit rate, which normally comes from
the video; for audio-only inputs it comes from `-R`, so set that to your
project's frame rate. A WAV's BWF time reference (samples since midnight) is
turned into a start timecode at that rate.

## Notes

- Audio is always resampled to 48 kHz, as OP-Atom requires.
- Timecode is written as non-drop-frame.
- Without bmx, each source file is converted in a single ffmpeg pass, even
  when it produces several MXF files. With bmx there is a temporary file in
  your temp folder, which is removed afterwards.

## Testing status

Tested on macOS (Apple silicon) with Homebrew ffmpeg 8.1 and bmx 1.6, by
converting generated test clips and checking the results with `ffprobe`, frame
checksums and the MXF tools:

- MOV output at 8-bit and 10-bit bitrates, stereo and multichannel audio
- OP-Atom output with and without bmx: stereo, 5.1, several audio tracks, video
  with no audio, WAV and M4A inputs, source timecode, file names with spaces
- That all files from one input share a clip ID when bmx is used, and that bmx
  does not change the picture
- The fallback to ffmpeg-only files when a bmx step fails
- `-F` with pyaaf2 1.7.1, with and without bmx: the AAF has one master clip
  whose tracks point at the right files (checked by reading it back), for
  video with stereo and 5.1 audio and for audio-only inputs; `--setup-aaf`; the
  startup checks for pyaaf2 and `AAF_PYTHON`, including the offer to install
  pyaaf2 when run at a terminal (answering yes and no); and the warning when the AAF
  cannot be written

**Not tested:**

- **Importing the OP-Atom files or the AAFs into Media Composer**, with or
  without bmx. This is the big one: whether it links the files into one clip,
  reads the timecode and 5.1 audio as hoped, and accepts the audio-only files
  has not been confirmed
- Linux and Windows (including the bmx builds for them)
- Frame rates of 50 and 59.94 fps, interlaced sources, and drop-frame timecode
- Whether a WAV's start time converted at 23.976 fps matches what your
  recorder and Avid would show
- DNxHD profiles other than 1080 (DNxHD 720, DNxHR)
