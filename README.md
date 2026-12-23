# ffmpeg_scripts

A collection of small command-line scripts built around [ffmpeg](https://ffmpeg.org/).
Click a script's documentation link for usage, options and requirements.

| Script | What it does | Docs |
|---|---|---|
| [`Extract_mov_images_for_photogrammetry.sh`](Extract_mov_images_for_photogrammetry.sh) | Extracts numbered still frames from a folder of videos at a chosen interval | [docs](docs/Extract_mov_images_for_photogrammetry.md) |
| [`mkv_rematch_audio.py`](mkv_rematch_audio.py) | Finds and fixes MKV files whose audio was swapped between episodes | [docs](docs/mkv_rematch_audio.md) |

Most scripts need `ffmpeg` on your `PATH` (for example `brew install ffmpeg` on macOS).
