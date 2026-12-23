# Extract_mov_images_for_photogrammetry.sh

[Back to the script list](../README.md) | [Script](../Extract_mov_images_for_photogrammetry.sh)

An interactive shell script that batch-converts every video in a folder into a
sequence of numbered PNG stills, for example to feed photogrammetry software.

## Requirements

- `ffmpeg` on your `PATH` (for example `brew install ffmpeg` on macOS)

## Usage

```sh
./Extract_mov_images_for_photogrammetry.sh
```

It asks for the following, and each prompt has a default you can accept by
pressing Enter:

1. **Frames per second to extract** - default `.33` (one frame every 3 seconds).
2. **Input directory** - the folder containing your videos. Tip: drag the folder
   from the Finder into the Terminal window instead of typing the path.
3. **File extension to match** - default `.mxf`. Use e.g. `.mov` or `.mp4` for
   other video types.
4. **Video filter** - an ffmpeg `-filter:v` string applied to every frame. The
   default (`crop=in_w:in_h*9/10:0:in_h*.3/10`) is only an example that crops
   burned-in text off the bottom of drone footage. Type `n` for no filter.
5. **Output directory** - must already exist and be writable.

## Output

For each matching file the script runs ffmpeg and writes
`<video name>0001.png`, `<video name>0002.png`, ... into the output directory.
