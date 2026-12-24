#!/bin/sh

# Bitrates (Mbps) ffmpeg's DNxHD encoder accepts for 1080-line video.
# 8-bit: all of them. 10-bit (-10): only 175, 185, 365 and 440.
DNXHD_BITRATES="36 45 75 90 115 120 145 175 185 220 240 365 440"
DNXHD_10BIT_BITRATES="175 185 365 440"

usage() {
	cat <<'EOF'
Usage: dnxhd_converter.sh [options] input_file [input_file ...]

Converts media for Avid Media Composer: video to 1080p DNxHD (115 Mbps, 8-bit
by default) and audio to 24-bit 48 kHz PCM, in a MOV file or (with -A) in
OP-Atom MXF files. Accepts one or more input files.

Options:
  -h            Show this help and exit
  -b mbps       DNxHD video bitrate in Mbps (default: 115). Valid values:
                36 45 75 90 115 120 145 175 185 220 240 365 440
                Common ones: 36 (offline/proxy), 115 (the default),
                175 (high quality), 220 (highest 8-bit quality)
  -10           Encode 10-bit instead of 8-bit (DNxHD 175X, 185X, 365X, 440X).
                Only valid with -b 175, 185, 365 or 440.
  -A            Write OP-Atom MXF instead of MOV (UNTESTED in Media Composer).
                See "OP-Atom" below.
  -X            With -A, don't use bmx even if it is installed
  -2            Audio: stereo mix of the first audio track (default for MOV)
  -m            Audio: keep every channel of every audio track (default for -A)
  -R rate       Edit rate for audio-only inputs with -A (default: 23.976).
                Use your project's frame rate: 23.976, 24, 25, 29.97, 30,
                50, 59.94 or 60. Files with video use the video's rate.
  -o output_dir Write output to this directory (created if needed). If
                omitted, output goes next to each source file.

MOV output: <name>-dnxhd<mbps>.mov, e.g. clip-dnxhd115.mov. Video is scaled
and padded to 1920x1080. Inputs with no video are skipped (use -A for those).

OP-Atom (-A): one stream per file, and audio must be mono, so each input gets
a folder <name>-dnxhd<mbps>-opatom/ holding <name>_v1.mxf (video, if any) and
<name>_a1.mxf, <name>_a2.mxf, ... (one per audio channel: a 5.1 track gives
six files). Audio-only inputs (e.g. WAV) give just the audio files. Every file
gets the clip name and the source's start timecode (or a WAV's BWF time
reference).
If the bmx tools (bmxtranswrap and raw2bmx) are on your PATH, the files also
share one clip ID, so Media Composer can link them into one clip. Get bmx from
https://github.com/bbc/bmx/releases. Without bmx, ffmpeg cannot link them, so
Media Composer is likely to show separate clips to sync (e.g. AutoSync by
timecode), and the files are named <name>_V1.mxf, <name>_A1.mxf, ...

Examples:
  dnxhd_converter.sh clip.mov                     # DNxHD 115 MOV
  dnxhd_converter.sh -b 36 clip.mov               # DNxHD 36 proxy
  dnxhd_converter.sh -b 175 -10 clip.mov          # 10-bit DNxHD 175X
  dnxhd_converter.sh -A clip.mov                  # OP-Atom MXF files
  dnxhd_converter.sh -A -R 25 sound_roll_01.wav   # audio-only OP-Atom, 25 fps
  dnxhd_converter.sh -o ./dailies clip1.mov clip2.mov
EOF
}

OUTPUTDIR=""
BITRATE="115"
TEN_BIT=false
OPATOM=false
NO_BMX=false
AUDIO_MODE=""        # stereo | keep ("" = default for the output type)
AUDIO_ONLY_RATE="23.976"
while [ $# -gt 0 ]; do
	case "$1" in
		-h|--help) usage; exit 0 ;;
		-b)
			if [ $# -lt 2 ]; then echo "-b needs a value, e.g. -b 36"; exit 1; fi
			BITRATE="${2%[Mm]}"; shift 2 ;;
		-10) TEN_BIT=true; shift ;;
		-A) OPATOM=true; shift ;;
		-X) NO_BMX=true; shift ;;
		-2) AUDIO_MODE="stereo"; shift ;;
		-m) AUDIO_MODE="keep"; shift ;;
		-R)
			if [ $# -lt 2 ]; then echo "-R needs a frame rate, e.g. -R 25"; exit 1; fi
			AUDIO_ONLY_RATE="$2"; shift 2 ;;
		-o)
			if [ $# -lt 2 ]; then echo "-o needs an output directory"; exit 1; fi
			OUTPUTDIR="$2"; shift 2 ;;
		--) shift; break ;;
		-*) echo "Unknown option: $1 (run with -h for help)"; exit 1 ;;
		*) break ;;
	esac
done

if [ $# -eq 0 ]; then
	usage
	exit 1
fi

# Startup checks
for tool in ffmpeg ffprobe; do
	if ! command -v "$tool" >/dev/null 2>&1; then
		echo "$tool is not found on your PATH. Please install ffmpeg (which includes ffprobe), e.g. with homebrew: brew install ffmpeg"
		exit 1
	fi
done
if ! ffmpeg -hide_banner -encoders 2>/dev/null | grep -q " dnxhd "; then
	echo "This ffmpeg build has no DNxHD encoder (dnxhd). Install a standard build, e.g. brew install ffmpeg"
	exit 1
fi
if [ "$OPATOM" = true ] && ! ffmpeg -hide_banner -muxers 2>/dev/null | grep -q " mxf_opatom "; then
	echo "This ffmpeg build cannot write OP-Atom MXF (no mxf_opatom muxer), so -A is unavailable."
	exit 1
fi

# bmx (bbc/bmx) is optional: with it, -A files share one clip ID so Media Composer can link them
USE_BMX=""
if [ "$OPATOM" = true ]; then
	if [ "$NO_BMX" = true ]; then
		echo "Note: -X given, so bmx will not be used; the OP-Atom files will not be linked to each other."
	elif command -v bmxtranswrap >/dev/null 2>&1 && command -v raw2bmx >/dev/null 2>&1; then
		USE_BMX=1
	else
		echo "Note: bmx (bmxtranswrap and raw2bmx) was not found on your PATH, so the OP-Atom files will not be"
		echo "      linked to each other. For linked clips, install bmx: https://github.com/bbc/bmx/releases"
		echo "      (see docs/dnxhd_converter.md for steps)."
	fi
fi

case " $DNXHD_BITRATES " in
	*" $BITRATE "*) ;;
	*) echo "Invalid DNxHD bitrate \"$BITRATE\". Valid values (Mbps): $DNXHD_BITRATES"; exit 1 ;;
esac

if [ "$TEN_BIT" = true ]; then
	case " $DNXHD_10BIT_BITRATES " in
		*" $BITRATE "*) ;;
		*) echo "10-bit DNxHD is only available at: $DNXHD_10BIT_BITRATES Mbps (you asked for $BITRATE)."; exit 1 ;;
	esac
	PIX_FMT="yuv422p10le"
	DEPTH_LABEL="10-bit"
else
	PIX_FMT="yuv422p"
	DEPTH_LABEL="8-bit"
fi

case "$AUDIO_ONLY_RATE" in
	23.976|23.98) AUDIO_ONLY_RATE="24000/1001" ;;
	29.97) AUDIO_ONLY_RATE="30000/1001" ;;
	59.94) AUDIO_ONLY_RATE="60000/1001" ;;
	24|25|30|50|60) ;;
	*) echo "Invalid -R rate \"$AUDIO_ONLY_RATE\": use 23.976, 24, 25, 29.97, 30, 50, 59.94 or 60"; exit 1 ;;
esac

if [ -z "$AUDIO_MODE" ]; then
	if [ "$OPATOM" = true ]; then AUDIO_MODE="keep"; else AUDIO_MODE="stereo"; fi
fi

if [ -n "$OUTPUTDIR" ] && [ ! -d "$OUTPUTDIR" ]; then
	mkdir -p "$OUTPUTDIR" || { echo "Could not create output directory: $OUTPUTDIR"; exit 1; }
fi

# scale/pad to 1080p, then convert to the DNxHD pixel format (8-bit 4:2:2, or
# 10-bit 4:2:2 with -10) so other source formats are reduced/converted correctly
VFILTER="scale=1920:1080:force_original_aspect_ratio=decrease,pad=1920:1080:(ow-iw)/2:(oh-ih)/2,format=${PIX_FMT}"
COLOR_ARGS="-color_range tv -colorspace bt709 -color_primaries bt709 -color_trc bt709"

# Prints a timecode for a BWF time reference: <samples since midnight> <sample rate> <edit rate>
bwf_timecode() {
	awk -v s="$1" -v sr="$2" -v rate="$3" 'BEGIN {
		n = split(rate, p, "/"); fps = (n == 2) ? p[1] / p[2] : p[1]
		base = int(fps + 0.5)
		f = int(s / sr * fps + 0.5)
		printf "%02d:%02d:%02d:%02d\n", int(f / (base * 3600)) % 24, int(f / (base * 60)) % 60, int(f / base) % 60, f % base
	}'
}

BMX_TMP=""
trap '[ -n "$BMX_TMP" ] && rm -rf "$BMX_TMP"' EXIT
trap 'exit 130' INT TERM

# OP-Atom with bmx: ffmpeg writes one temporary MXF (or, for audio-only inputs, temporary WAV
# files) and bmx splits it into Avid-style OP-Atom files that share one material package ID.
# Uses globals set in the main loop. Returns non-zero if anything fails.
encode_opatom_bmx() {
	BMX_TMP=$(mktemp -d "${TMPDIR:-/tmp}/dnxhd_opatom.XXXXXX") || return 1
	rm -f "${OUTFOLDER}/${STEM}_"*.mxf
	if [ -n "$VIDX" ]; then
		set -- -y -i "$INPUTFILE" -map "0:$VIDX" -vf "$VFILTER" -c:v dnxhd -b:v "${BITRATE}M" -pix_fmt "$PIX_FMT" $COLOR_ARGS
		if [ -n "$AUDIO_STREAMS" ]; then
			if [ "$AUDIO_MODE" = "stereo" ]; then
				set -- "$@" -map "0:a:0" -ac 2
			else
				for stream in $AUDIO_STREAMS; do set -- "$@" -map "0:${stream%,*}"; done
			fi
			set -- "$@" -c:a pcm_s24le -ar 48000
		fi
		set -- "$@" ${TC:+-timecode "$TC"} -f mxf "$BMX_TMP/source.mxf"
		ffmpeg "$@" || { rm -rf "$BMX_TMP"; return 1; }
		bmxtranswrap -t avid -o "${OUTFOLDER}/${STEM}" --clip "$STEM" "$BMX_TMP/source.mxf" >"$BMX_TMP/bmx.log" 2>&1 \
			|| { tail -n 5 "$BMX_TMP/bmx.log"; rm -rf "$BMX_TMP"; return 1; }
	else
		# Audio-only: one temporary WAV per audio track, then raw2bmx makes the MXFs
		set --
		k=0
		for stream in $AUDIO_STREAMS; do
			k=$((k + 1))
			[ "$AUDIO_MODE" = "stereo" ] && [ "$k" -gt 1 ] && break
			if [ "$AUDIO_MODE" = "stereo" ]; then chan="-ac 2"; else chan=""; fi
			ffmpeg -nostdin -v error -y -i "$INPUTFILE" -map "0:${stream%,*}" -c:a pcm_s24le -ar 48000 $chan -rf64 auto -f wav "$BMX_TMP/audio$k.wav" \
				|| { rm -rf "$BMX_TMP"; return 1; }
			set -- "$@" --wave "$BMX_TMP/audio$k.wav"
		done
		raw2bmx -t avid -f "$EDIT_RATE" ${TC:+-y "$TC"} -o "${OUTFOLDER}/${STEM}" --clip "$STEM" "$@" >"$BMX_TMP/bmx.log" 2>&1 \
			|| { tail -n 5 "$BMX_TMP/bmx.log"; rm -rf "$BMX_TMP"; return 1; }
	fi
	rm -rf "$BMX_TMP"
	return 0
}

# Writes the OP-Atom files with ffmpeg alone (not linked to each other)
encode_opatom_ffmpeg() {
	set -- -y -i "$INPUTFILE"
	if [ -n "$VIDX" ]; then
		set -- "$@" -map "0:$VIDX" -vf "$VFILTER" -c:v dnxhd -b:v "${BITRATE}M" -pix_fmt "$PIX_FMT" $COLOR_ARGS \
			-metadata material_package_name="$STEM" ${TC:+-timecode "$TC"} \
			-f mxf_opatom "${OUTFOLDER}/${STEM}_V1.mxf"
	fi
	n=0
	if [ -z "$AUDIO_STREAMS" ]; then
		:
	elif [ "$AUDIO_MODE" = "stereo" ]; then
		for ch in 0 1; do
			n=$((n + 1))
			set -- "$@" -map "0:a:0" -af "aresample=48000,aformat=channel_layouts=stereo,pan=mono|c0=c$ch" \
				-c:a pcm_s24le -ar 48000 -mxf_audio_edit_rate "$EDIT_RATE" \
				-metadata material_package_name="$STEM" ${TC:+-timecode "$TC"} \
				-f mxf_opatom "${OUTFOLDER}/${STEM}_A${n}.mxf"
		done
	else
		for stream in $AUDIO_STREAMS; do
			idx=${stream%,*}
			channels=${stream#*,}
			ch=0
			while [ "$ch" -lt "$channels" ]; do
				n=$((n + 1))
				set -- "$@" -map "0:$idx" -af "aresample=48000,pan=mono|c0=c$ch" \
					-c:a pcm_s24le -ar 48000 -mxf_audio_edit_rate "$EDIT_RATE" \
					-metadata material_package_name="$STEM" ${TC:+-timecode "$TC"} \
					-f mxf_opatom "${OUTFOLDER}/${STEM}_A${n}.mxf"
				ch=$((ch + 1))
			done
		done
	fi
	ffmpeg "$@"
}

# Process each input file
for INPUTFILE in "$@"; do
	if [ ! -f "$INPUTFILE" ]; then
		echo "Skipping (not a file): $INPUTFILE"
		continue
	fi

	STEM=$(basename "$INPUTFILE" | sed 's/\.[^.]*$//')
	if [ -n "$OUTPUTDIR" ]; then
		BASEDIR="$OUTPUTDIR"
	else
		BASEDIR=$(dirname "$INPUTFILE")
	fi

	# First real video stream (cover art in audio files is ignored) and the audio streams
	VIDX=$(ffprobe -v error -select_streams v -show_entries stream=index:stream_disposition=attached_pic -of csv=p=0 "$INPUTFILE" | awk -F, '$2 == 0 { print $1; exit }')
	AUDIO_STREAMS=$(ffprobe -v error -select_streams a -show_entries stream=index,channels -of csv=p=0 "$INPUTFILE" | tr '\n' ' ')
	if [ -z "$VIDX" ] && [ -z "$AUDIO_STREAMS" ]; then
		echo "Skipping (no video or audio found): $INPUTFILE"
		continue
	fi

	if [ "$OPATOM" = false ]; then
		if [ -z "$VIDX" ]; then
			echo "Skipping (no video; use -A to make OP-Atom audio files): $INPUTFILE"
			continue
		fi
		OUT="${BASEDIR}/${STEM}-dnxhd${BITRATE}.mov"
		echo "Converting: $INPUTFILE -> $OUT (DNxHD ${BITRATE} Mbps, ${DEPTH_LABEL})"

		if [ "$AUDIO_MODE" = "stereo" ]; then
			set -- -map "0:a:0?" -ac 2
		else
			set -- -map "0:a?"
		fi
		ffmpeg -y -i "$INPUTFILE" -map "0:$VIDX" "$@" \
			-vf "$VFILTER" -c:v dnxhd -b:v "${BITRATE}M" -pix_fmt "$PIX_FMT" \
			-c:a pcm_s24le -ar 48000 \
			$COLOR_ARGS \
			-f mov "$OUT" || { echo "Failed: $INPUTFILE"; exit 1; }
		continue
	fi

	OUTFOLDER="${BASEDIR}/${STEM}-dnxhd${BITRATE}-opatom"
	[ -z "$VIDX" ] && OUTFOLDER="${BASEDIR}/${STEM}-opatom"
	mkdir -p "$OUTFOLDER" || { echo "Could not create folder: $OUTFOLDER"; exit 1; }

	if [ -n "$VIDX" ]; then
		EDIT_RATE=$(ffprobe -v error -select_streams "$VIDX" -show_entries stream=r_frame_rate -of default=nw=1:nk=1 "$INPUTFILE" | head -n 1)
	else
		EDIT_RATE="$AUDIO_ONLY_RATE"
	fi

	# Source timecode: video stream tag, then container tag, then a timecode track,
	# then (for WAV) the BWF time reference converted at the edit rate
	TC=""
	[ -n "$VIDX" ] && TC=$(ffprobe -v error -select_streams "$VIDX" -show_entries stream_tags=timecode -of default=nw=1:nk=1 "$INPUTFILE" | head -n 1)
	[ -z "$TC" ] && TC=$(ffprobe -v error -show_entries format_tags=timecode -of default=nw=1:nk=1 "$INPUTFILE" | head -n 1)
	[ -z "$TC" ] && TC=$(ffprobe -v error -show_entries stream_tags=timecode -of default=nw=1:nk=1 "$INPUTFILE" | sed -n '/./{p;q;}')
	if [ -z "$TC" ] && [ -n "$AUDIO_STREAMS" ]; then
		TIME_REF=$(ffprobe -v error -show_entries format_tags=time_reference -of default=nw=1:nk=1 "$INPUTFILE" | head -n 1)
		SAMPLE_RATE=$(ffprobe -v error -select_streams a:0 -show_entries stream=sample_rate -of default=nw=1:nk=1 "$INPUTFILE" | head -n 1)
		case "$TIME_REF" in
			''|*[!0-9]*) ;;
			*) [ -n "$SAMPLE_RATE" ] && TC=$(bwf_timecode "$TIME_REF" "$SAMPLE_RATE" "$EDIT_RATE") ;;
		esac
	fi

	if [ -n "$VIDX" ]; then
		WHAT="DNxHD ${BITRATE} Mbps ${DEPTH_LABEL}"
	else
		WHAT="audio only"
	fi
	echo "Converting: $INPUTFILE -> $OUTFOLDER/ (OP-Atom${USE_BMX:+ via bmx}, ${WHAT}, ${AUDIO_MODE} audio, edit rate ${EDIT_RATE}, timecode ${TC:-none})"
	if [ -n "$USE_BMX" ]; then
		if ! encode_opatom_bmx; then
			echo "Warning: the bmx step failed for $INPUTFILE; writing unlinked ffmpeg-only OP-Atom files instead."
			rm -f "${OUTFOLDER}/${STEM}_"*.mxf
			encode_opatom_ffmpeg || { echo "Failed: $INPUTFILE"; exit 1; }
		fi
	else
		encode_opatom_ffmpeg || { echo "Failed: $INPUTFILE"; exit 1; }
	fi
done

echo "Done."
