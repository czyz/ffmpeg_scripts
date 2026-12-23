#!/bin/sh

# Makes a "filmstrip" contact sheet: one JPEG with 4 frames sampled at evenly
# spaced points through a clip, tiled side by side.
#
# Requires: ffmpeg and ffprobe on your PATH (brew install ffmpeg).
# No fonts are needed -- see the note at the bottom if you want to add a
# burned-in timecode.

usage() {
	cat <<EOF
Usage: $(basename "$0") input_file output_directory resolution shot_name

  input_file        the video to sample
  output_directory  existing folder to write the JPEG into
  resolution        width of each tile in pixels, e.g. 480 (height follows the aspect ratio)
  shot_name         used to name the output: <shot_name>-strip.jpg

Example:
  $(basename "$0") clip.mov ./strips 480 shot_010
EOF
}

#Arguments are
# $1 -- input file
# $2 -- output directory
# $3 -- video resolution (e.g. 1280x720)
# $4 -- Shot name

if [ $# -ne 4 ]; then
	usage
	exit 1
fi

for tool in ffmpeg ffprobe; do
	if ! command -v "$tool" >/dev/null 2>&1; then
		echo "$tool is not found on your PATH. Please install it using homebrew (brew install ffmpeg)."
		exit 1
	fi
done

# setting variables
INPUTFILE="$1"
OUTPUTDIR="$2"
RESOLUTION="$3"
SHOTNAME="$4"

if [ ! -f "$INPUTFILE" ]; then
	echo "Input file not found: $INPUTFILE"
	exit 1
fi
if [ ! -d "$OUTPUTDIR" ] || [ ! -w "$OUTPUTDIR" ]; then
	echo "Output directory does not exist or is not writable: $OUTPUTDIR"
	exit 1
fi

# and let's set up the name of the output filename
FILENAMENEW=${SHOTNAME}-strip.jpg

echo
echo "processing $INPUTFILE"
echo "shot name input is ${SHOTNAME}"
echo "filename will be $FILENAMENEW"
echo

# get duration of clip
DURATION=`ffprobe "$INPUTFILE" -select_streams v -show_entries stream=duration -of default=nk=1:nw=1 -v quiet`

ffmpeg -v error -y -i "$INPUTFILE" -filter_complex "select='isnan(prev_selected_t)+gte(t-prev_selected_t\,($DURATION/4))',scale=$RESOLUTION:-1,tile=layout=4x1" -vframes 1 -q:v 10 "$OUTPUTDIR/$FILENAMENEW" || { echo "ffmpeg failed."; exit 1; }

echo "wrote $OUTPUTDIR/$FILENAMENEW"


# An earlier attempt to burn a timecode onto the strip. The burn happens but the
# timecode is wrong, and it needs a monospaced font file. If you pick this up, set
#   MONOFONTFILE=/path/to/font.ttf
# (for example Saxmono, https://www.dafont.com/saxmono.font) and check it exists first:
#   [ -r "$MONOFONTFILE" ] || { echo "Font not found: $MONOFONTFILE"; exit 1; }
#
#ffmpeg -i "$INPUTFILE" -filter_complex "select='isnan(prev_selected_t)+gte(t-prev_selected_t\,($DURATION/4))',scale=$RESOLUTION:-1, \
#drawtext=fontfile=$MONOFONTFILE:timecode='$TIMECODE': fontsize=16 : r=23.976: x=(w/20): y=(h/10): fontcolor=white: box=1: boxcolor=0x00000099 : boxborderw=5, \
#tile=layout=4x1" -vframes 1 -q:v 10 "$OUTPUTDIR/$FILENAMENEW"
