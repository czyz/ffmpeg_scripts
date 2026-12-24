# ffmpeg_scripts

A collection of small command-line scripts built around [ffmpeg](https://ffmpeg.org/).
Click a script's documentation link for usage, options and requirements.

| Script | What it does | Docs |
|---|---|---|
| [`hevc_encode_videotoolbox_stereo_v5.sh`](hevc_encode_videotoolbox_stereo_v5.sh) | Batch re-encodes video to HEVC with hardware encoding (Apple VideoToolbox; NVIDIA, Intel and AMD support is **untested**), with optional VMAF quality check | [docs](docs/hevc_encode_videotoolbox_stereo_v5.md) |
| [`dnxhd_converter.sh`](dnxhd_converter.sh) | Converts video (and, for OP-Atom, audio) to DNxHD MOV or OP-Atom MXF for Avid Media Composer, optionally with an AAF per clip (OP-Atom and AAF are **untested** in Media Composer) | [docs](docs/dnxhd_converter.md) |
| [`VMAF_compare_files.sh`](VMAF_compare_files.sh) | Scores how closely an encoded video matches its source (VMAF) at sampled moments | [docs](docs/VMAF_compare_files.md) |
| [`mkv_rematch_audio.py`](mkv_rematch_audio.py) | Finds and fixes MKV files whose audio was swapped between episodes | [docs](docs/mkv_rematch_audio.md) |
| [`Extract_mov_images_for_photogrammetry.sh`](Extract_mov_images_for_photogrammetry.sh) | Extracts numbered still frames from a folder of videos at a chosen interval | [docs](docs/Extract_mov_images_for_photogrammetry.md) |
| [`Codebook_filmstrip.sh`](Codebook_filmstrip.sh) | Makes a one-row JPEG contact sheet of 4 evenly spaced frames from a clip | [docs](docs/Codebook_filmstrip.md) |

Most scripts need `ffmpeg` on your `PATH` (for example `brew install ffmpeg` on macOS). The scripts have been tried on macOS only. The docs for the HEVC encoder, VMAF and DNxHD scripts have a "Testing status" section listing what has and has not been tested.
