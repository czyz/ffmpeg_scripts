# mkv_rematch_audio.py

[Back to the script list](../README.md) | [Script](../mkv_rematch_audio.py)

Some Blu-ray rips end up with the audio (and often the subtitles) of a
*different* episode than the video they are muxed with, for example the file
for S02E15 showing S02E15's picture but playing S02E16's sound. Given any
number of `.mkv` files from the same set, this script works out which audio
belongs with which video, shows you the proposed re-matching, and - only after
you confirm - writes **new** files that pair each video with its correct audio.

- Originals are never modified, moved or overwritten.
- Output files are named `<video file name>--corrected.mkv`, next to the video
  file. An existing output is never overwritten.
- Streams are copied (`-c copy`): no re-encoding, so it is fast and lossless.
- All audio tracks of a file move together as a set. There is no per-track
  fixing and no audio/video sync-offset correction.

## Requirements

- Python 3.9 or newer (standard library only; nothing to `pip install`)
- `ffmpeg` and `ffprobe` on your `PATH`, built with the `blackdetect` and
  `scale` filters and the Matroska muxer (the script checks this itself and
  prints install steps for your OS if something is missing)
- Free disk space next to your videos: each corrected file is roughly the size
  of the original

## How it works

Picture and sound of one episode share "fingerprints": at each act break the
picture fades to black and the sound goes quiet at the same moment.

1. **Scan** - each file is scanned for fades to black in the video and for
   near-silent stretches in the audio. Results are cached, so re-running is fast.
2. **Match** - every video is compared with every file's audio, and the best
   overall one-to-one assignment is chosen (using the Hungarian algorithm).
3. **Review** - a catalog and the proposed matching are printed, with
   `LOW CONFIDENCE` and `AMBIGUOUS` warnings where the evidence is weak.
4. **Remux** - after confirmation, the corrected files are written with ffmpeg.

Matching by stream duration alone does not work for broadcast TV, where
episodes are cut to the same length, so duration is used only as a fallback
(for files with fewer than two detected fades).

## Usage

```sh
./mkv_rematch_audio.py [options] FILE.mkv [FILE.mkv ...]
```

Every video's correct audio has to be inside the batch you pass in, so give it
the whole set of episodes that could have been mixed up. Run it with no
arguments, or with `-h`, for the full help including a live check of your
installed requirements.

Show what is wrong without changing anything (recommended first step):

```sh
./mkv_rematch_audio.py --dry-run ~/Downloads/*S02E*.mkv
```

Fix the files, asking before writing anything. Use `--subs-from audio` when the
subtitles were swapped together with the audio:

```sh
./mkv_rematch_audio.py --subs-from audio ~/Downloads/*S02E*.mkv
```

Other examples:

```sh
./mkv_rematch_audio.py --list --breaks *.mkv        # per-track durations and detected breaks
./mkv_rematch_audio.py --no-cache --jobs 2 *.mkv    # ignore the cache, scan 2 files at once
```

## Options

| Option | Meaning |
|---|---|
| `-m`, `--mode {auto,breaks,duration}` | Matching strategy (default `auto`: act breaks, falling back to duration) |
| `-b`, `--break-tolerance` | Max seconds between a video fade and an audio silence to count as aligned (default 2.5) |
| `-t`, `--tolerance` | Tolerance in seconds for duration mode (default 1.0) |
| `--subs-from {video,audio,none}` | Which file to take subtitles/attachments from (default `video`) |
| `-j`, `--jobs` | Files to scan in parallel (default up to 3) |
| `--no-cache` | Ignore cached scan results |
| `-y`, `--yes` | Create all proposed files without prompting |
| `-n`, `--dry-run` | Only show the catalog and proposal |
| `-l`, `--list` | Just list each file's video/audio durations, then exit (add `--breaks` for the catalog) |
| `-h`, `--help` | Full help with a requirements check |

## Tips

- Scanning is the slow part, about a minute per 45-minute episode.
- Heed `LOW CONFIDENCE` / `AMBIGUOUS` warnings; answer `s` at the prompt to
  approve swaps one at a time.
- Check a corrected file (play a minute near the end, or run
  `./mkv_rematch_audio.py --list yourfile--corrected.mkv`) before deleting any
  originals.
