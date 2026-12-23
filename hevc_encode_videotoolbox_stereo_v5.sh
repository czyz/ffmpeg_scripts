#!/bin/sh

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
VMAF_COMPARE_SCRIPT="${SCRIPT_DIR}/VMAF_compare_files.sh"

# Function to display usage information
print_usage() {
    echo "Usage: $0 [-b bitrate] [-s] [-i] [-V] [-E encoder] [-S] [-o output_dir] [-c] [-r] [-a audio_track] [-x text_track] [-O format] [-p] [-m] [-2] [-K] [-f args] [-t resolution] [-d] [-D duration] input_file [input_file...]"
    echo "Options:"
    echo "  -b bitrate     Specify video bitrate (default: 6000k)"
    echo "                 Example: -b 4000k"
    echo "  -s            Silent mode (skip review and menu, encode immediately)"
    echo "  -i            Interactive review: show execution plan, then proceed or configure"
    echo "                (without -i or -s, file analysis and configuration menu still run)"
    echo "  -V            After encoding, run a quick VMAF stills check (source vs output)"
    echo "                Also runs automatically with -i when video is re-encoded"
    echo "  -E encoder    Choose the HEVC encoder: videotoolbox (Apple), nvenc (NVIDIA),"
    echo "                qsv (Intel Quick Sync), amf (AMD) or software. Default: detect which"
    echo "                hardware encoder works and use it (non-Apple ones are UNTESTED)"
    echo "  -S            Same as -E software: SOFTWARE encoding (libx265). Much slower."
    echo "                Never used automatically: if no hardware encoder works the script"
    echo "                warns and asks (or, with -s, stops)"
    echo "  -o output_dir Output directory (default: same as input file)"
    echo "  -c            Keep chapter marks (default: exclude)"
    echo "  -r            Keep original resolution (default: scale to 1920x1080)"
    echo "  -a track      Specify audio track number (0-based index)"
    echo "                Use 'all' to include all audio tracks"
    echo "  -x track      Specify subtitle/text track (0-based index)"
    echo "                Use 'all' to include all subtitle tracks (MP4 supports multiple)"
    echo "  -O format     Output container: mp4 or mkv (default: mp4)"
    echo "  -p            Copy compatible streams instead of transcoding"
    echo "  -m            Force preserve original audio channel layout when transcoding"
    echo "  -2            Force downmix to stereo when transcoding (overrides auto-preserve)"
    echo "  -K            Blu-ray preset: MKV output, keep chapters, copy audio & subtitles when"
    echo "                possible; copy HEVC video, re-encode H.264/other to HEVC at -b bitrate"
    echo "                Multichannel tracks auto-preserve layout unless -2 is passed"
    echo "  -f args       Specify additional FFmpeg arguments (in quotes)"
    echo "                Example: -f \"-loglevel error -stats\""
    echo "  -t resolution Specify target resolution to fit within (default: 1920x1080)"
    echo "                Example: -t 3840x2160 or -t 1280x720"
    echo "  -d            Enable split output by duration (default: no)"
    echo "  -D duration   Specify split duration in seconds or frames (default: 60s)"
    echo "                Example: -D 120 (120 seconds) or -D 3000f (3000 frames)"
    echo "Example:"
    echo "  $0 video1.mkv video2.mkv"
    echo "  $0 -b 4000k video1.mkv"
    echo "  $0 -s -b 4000k -o /path/to/output -c -r -a 1 video1.mkv"
    echo "  $0 -O mkv -a 0 movie.mkv           # MKV container, normal track selection rules"
    echo "  $0 -2 -a 0 movie.mkv               # downmix 5.1 to stereo AAC"
    echo "  $0 -x 2 movie.mkv                  # include subtitle track 2"
    echo "  $0 -x all movie.mkv                # include all subtitle tracks"
    echo "  $0 -K -b 4000k blu_ray_rip.mkv     # Blu-ray preset; interactive menu (use -s to skip)"
    echo "  $0 -i -K -b 4000k blu_ray_rip.mkv # plan summary, then proceed or configure"
    echo "  $0 -t 3840x2160 video1.mkv"
    echo "  $0 -d -D 120 video1.mkv"
    exit 1
}

# Check if no arguments provided
if [ $# -eq 0 ]; then
    print_usage
fi

output_dir=""    # Empty means use input file directory
bitrate="6000k"  # Default bitrate value
ffmpeg_args=""   # Additional FFmpeg arguments
silent_mode=false
interactive_review=false
vmaf_check=false
encoder_request=""        # from -E / -S: videotoolbox | nvenc | qsv | amf | software ("" = detect)
video_encoder=""          # ffmpeg encoder actually used, set at startup (e.g. hevc_videotoolbox, libx265)
vmaf_stills=5
keep_chapters=false
keep_resolution=false
audio_track=""
text_track=""
copy_streams=false
maintain_channels=false
maintain_channels_explicit=false
stereo_downmix=false
mkv_mode=false
output_ext="mp4"
target_resolution="1920x1080"  # Default target resolution
split_duration_enabled=false  # Enable split output by duration
split_duration_value="60"     # Default split duration in seconds (stored as frames internally)
split_duration_unit="seconds" # Unit: "seconds" or "frames"
# Parse arguments
while [ $# -gt 0 ]; do
    case "$1" in
        -b)
            if [ $# -lt 2 ]; then
                echo "Error: Bitrate value not provided"
                print_usage
            fi
            bitrate="$2"
            shift 2
            ;;
        -s)
            silent_mode=true
            shift
            ;;
        -i)
            interactive_review=true
            shift
            ;;
        -V)
            vmaf_check=true
            shift
            ;;
        -S)
            encoder_request="software"
            shift
            ;;
        -E)
            if [ $# -lt 2 ]; then
                echo "Error: Encoder name not provided"
                print_usage
            fi
            case "$2" in
                videotoolbox|nvenc|qsv|amf|software)
                    encoder_request="$2"
                    ;;
                *)
                    echo "Error: -E must be one of: videotoolbox, nvenc, qsv, amf, software"
                    print_usage
                    ;;
            esac
            shift 2
            ;;
        -o)
            if [ $# -lt 2 ]; then
                echo "Error: Output directory not provided"
                print_usage
            fi
            output_dir="$2"
            shift 2
            ;;
        -c)
            keep_chapters=true
            shift
            ;;
        -r)
            keep_resolution=true
            shift
            ;;
        -a)
            if [ $# -lt 2 ]; then
                echo "Error: Audio track not provided"
                print_usage
            fi
            audio_track="$2"
            shift 2
            ;;
        -p)
            copy_streams=true
            shift
            ;;
        -m)
            maintain_channels=true
            maintain_channels_explicit=true
            shift
            ;;
        -2)
            stereo_downmix=true
            shift
            ;;
        -O)
            if [ $# -lt 2 ]; then
                echo "Error: Output format not provided"
                print_usage
            fi
            case "$2" in
                mp4|mkv)
                    output_ext="$2"
                    ;;
                *)
                    echo "Error: Output format must be 'mp4' or 'mkv'"
                    print_usage
                    ;;
            esac
            shift 2
            ;;
        -x)
            if [ $# -lt 2 ]; then
                echo "Error: Text/subtitle track not provided"
                print_usage
            fi
            text_track="$2"
            shift 2
            ;;
        -K)
            mkv_mode=true
            shift
            ;;
        -f)
            if [ $# -lt 2 ]; then
                echo "Error: FFmpeg arguments not provided"
                print_usage
            fi
            ffmpeg_args="$2"
            shift 2
            ;;
        -t)
            if [ $# -lt 2 ]; then
                echo "Error: Target resolution not provided"
                print_usage
            fi
            target_resolution="$2"
            shift 2
            ;;
        -d)
            split_duration_enabled=true
            shift
            ;;
        -D)
            if [ $# -lt 2 ]; then
                echo "Error: Split duration value not provided"
                print_usage
            fi
            split_duration_value="$2"
            # Check if value ends with 'f' for frames
            if echo "$split_duration_value" | grep -qE 'f$'; then
                split_duration_unit="frames"
                split_duration_value=$(echo "$split_duration_value" | sed 's/f$//')
            else
                split_duration_unit="seconds"
            fi
            shift 2
            ;;
        *)
            break
            ;;
    esac
done

# Check if no input files after parsing options
if [ $# -eq 0 ]; then
    echo "Error: No input files provided"
    print_usage
fi

# Blu-ray preset (-K): preserve tracks, copy when compatible, MKV output
if [ "$mkv_mode" = true ]; then
    output_ext="mkv"
    copy_streams=true
    keep_chapters=true
    maintain_channels=true
    maintain_channels_explicit=true
    if [ -z "$audio_track" ]; then
        audio_track="all"
    fi
    if [ -z "$text_track" ]; then
        text_track="all"
    fi
fi

# Copy video only when already HEVC. Blu-ray preset (-K) re-encodes H.264 to HEVC at -b.
should_copy_video_stream() {
    if [ "$copy_streams" != true ]; then
        return 1
    fi
    if [ "$video_codec" = "hevc" ]; then
        return 0
    fi
    if [ "$mkv_mode" = true ]; then
        return 1
    fi
    if [ "$video_codec" = "h264" ]; then
        return 0
    fi
    return 1
}

# Re-run script with current option state (for interactive menu)
reexec_script() {
    set -- "$0" -b "$bitrate"
    if [ -n "$output_dir" ]; then
        set -- "$@" -o "$output_dir"
    fi
    if [ "$keep_chapters" = true ]; then
        set -- "$@" -c
    fi
    if [ "$keep_resolution" = true ]; then
        set -- "$@" -r
    else
        set -- "$@" -t "$target_resolution"
    fi
    if [ -n "$audio_track" ]; then
        set -- "$@" -a "$audio_track"
    fi
    if [ -n "$text_track" ]; then
        set -- "$@" -x "$text_track"
    fi
    if [ "$copy_streams" = true ]; then
        set -- "$@" -p
    fi
    set -- "$@" -O "$output_ext"
    if [ "$stereo_downmix" = true ]; then
        set -- "$@" -2
    elif [ "$maintain_channels" = true ]; then
        set -- "$@" -m
    fi
    if [ "$mkv_mode" = true ]; then
        set -- "$@" -K
    fi
    if [ "$interactive_review" = true ]; then
        set -- "$@" -i
    fi
    if [ "$vmaf_check" = true ]; then
        set -- "$@" -V
    fi
    if [ -n "$video_encoder" ]; then
        # Pass the encoder already chosen at startup so the re-run does not ask again.
        set -- "$@" -E "$(encoder_short_name "$video_encoder")"
    fi
    if [ -n "$ffmpeg_args" ]; then
        set -- "$@" -f "$ffmpeg_args"
    fi
    if [ "$split_duration_enabled" = true ]; then
        if [ "$split_duration_unit" = "frames" ]; then
            set -- "$@" -d -D "${split_duration_value}f"
        else
            set -- "$@" -d -D "$split_duration_value"
        fi
    fi
    set -- "$@" "${input_files[@]}"
    exec "$@"
}

# Function to create output directory with optional timestamp and conflict avoidance
# Usage: create_output_directory <base_dir> <dir_name> [add_timestamp] [avoid_conflicts]
#   base_dir: Parent directory where the new directory will be created (use "." for current dir)
#   dir_name: Name for the directory (should already be parsed, no extensions)
#   add_timestamp: "true" to append timestamp in format _YYMMDD_HHMM (default: false)
#   avoid_conflicts: "true" to append _1, _2, etc. if directory already exists (default: true)
# Returns: full path to created directory (via echo, use with $())
create_output_directory() {
    local base_dir="$1"
    local dir_name="$2"
    local add_timestamp="${3:-false}"
    local avoid_conflicts="${4:-true}"
    
    # Add timestamp if requested (format: dirname_YYMMDD_HHMM)
    if [ "$add_timestamp" = "true" ]; then
        local timestamp=$(date +"%y%m%d_%H%M")
        dir_name="${dir_name}_${timestamp}"
    fi
    
    # Determine base path
    local base_path
    if [ -n "$base_dir" ] && [ "$base_dir" != "." ]; then
        base_path="$base_dir"
    else
        base_path="."
    fi
    
    # Ensure base directory exists
    if [ "$base_path" != "." ] && [ ! -d "$base_path" ]; then
        mkdir -p "$base_path" || {
            echo "Error: Failed to create base directory '$base_path'" >&2
            exit 1
        }
    fi
    
    # Find available directory name (handle conflicts if requested)
    local full_path
    if [ "$base_path" = "." ]; then
        full_path="$dir_name"
    else
        full_path="$base_path/$dir_name"
    fi
    
    local counter=1
    
    if [ "$avoid_conflicts" = "true" ]; then
        while [ -d "$full_path" ]; do
            # Always append counter at the end: dirname_YYMMDD_HHMM_1, dirname_1, etc.
            if [ "$base_path" = "." ]; then
                full_path="${dir_name}_${counter}"
            else
                full_path="$base_path/${dir_name}_${counter}"
            fi
            counter=$((counter + 1))
        done
    fi
    
    # Create directory
    mkdir -p "$full_path" || {
        echo "Error: Failed to create output directory '$full_path'" >&2
        exit 1
    }
    
    # Return the full path
    echo "$full_path"
}

# ---------------------------------------------------------------------------
# Startup checks: required tools, then the HEVC encoder (hardware by default).
# Runs before anything is written, so a failed check leaves no files behind.
# ---------------------------------------------------------------------------

# Exit with a clear message if a required command-line tool is missing.
check_required_tools() {
    local missing=""
    local tool
    for tool in ffmpeg ffprobe python3 bc awk; do
        if ! command -v "$tool" >/dev/null 2>&1; then
            missing="$missing $tool"
        fi
    done
    if [ -z "$missing" ]; then
        return 0
    fi

    echo "Error: required tool(s) not found on your PATH:$missing" >&2
    echo "" >&2
    local ffmpeg_hint_shown=false
    for tool in $missing; do
        case "$tool" in
            ffmpeg|ffprobe)
                if [ "$ffmpeg_hint_shown" = false ]; then
                    echo "  - ffmpeg and ffprobe (one package provides both): brew install ffmpeg" >&2
                    ffmpeg_hint_shown=true
                fi
                ;;
            python3)
                echo "  - python3 (reads track information): brew install python, or xcode-select --install" >&2
                ;;
            bc)
                echo "  - bc (size estimates): normally included with macOS; on Linux: sudo apt install bc" >&2
                ;;
            awk)
                echo "  - awk (calculations): normally included with macOS and Linux" >&2
                ;;
        esac
    done
    echo "" >&2
    echo "Install what is missing, open a NEW terminal, and run this script again." >&2
    exit 1
}

# True if this ffmpeg build lists the named encoder.
ffmpeg_has_encoder() {
    ffmpeg -hide_banner -encoders 2>/dev/null | awk -v name="$1" '$2 == name { found = 1 } END { exit !found }'
}

# True if this ffmpeg build lists the named filter.
ffmpeg_has_filter() {
    ffmpeg -hide_banner -filters 2>/dev/null | awk -v name="$1" '$2 == name { found = 1 } END { exit !found }'
}

# Hardware HEVC encoders this script knows, in order of preference when more than
# one works. Only hevc_videotoolbox (Apple) has been tested; nvenc, qsv and amf
# take the same -c:v/-b:v arguments but are UNTESTED here.
HARDWARE_ENCODERS="hevc_videotoolbox hevc_nvenc hevc_qsv hevc_amf"

# Short name (as used with -E) -> ffmpeg encoder name
encoder_ffmpeg_name() {
    case "$1" in
        videotoolbox) echo "hevc_videotoolbox" ;;
        nvenc)        echo "hevc_nvenc" ;;
        qsv)          echo "hevc_qsv" ;;
        amf)          echo "hevc_amf" ;;
        software)     echo "libx265" ;;
    esac
}

# ffmpeg encoder name -> short name
encoder_short_name() {
    case "$1" in
        hevc_videotoolbox) echo "videotoolbox" ;;
        hevc_nvenc)        echo "nvenc" ;;
        hevc_qsv)          echo "qsv" ;;
        hevc_amf)          echo "amf" ;;
        libx265)           echo "software" ;;
    esac
}

# Human-readable description of an ffmpeg encoder name
encoder_description() {
    case "$1" in
        hevc_videotoolbox) echo "Apple VideoToolbox hardware (hevc_videotoolbox)" ;;
        hevc_nvenc)        echo "NVIDIA NVENC hardware (hevc_nvenc) - untested" ;;
        hevc_qsv)          echo "Intel Quick Sync hardware (hevc_qsv) - untested" ;;
        hevc_amf)          echo "AMD AMF hardware (hevc_amf) - untested" ;;
        libx265)           echo "SOFTWARE x265 (libx265) - much slower" ;;
        *)                 echo "$1" ;;
    esac
}

# Being listed does not prove the hardware exists, so actually open the encoder
# (name as the first argument) on a tiny synthetic clip.
hardware_encoder_works() {
    ffmpeg -nostdin -hide_banner -v error \
        -f lavfi -i "color=c=black:s=1280x720:r=24:d=0.5" \
        -frames:v 4 -c:v "$1" -b:v 2000k -f null - >/dev/null 2>&1
}

print_software_encoding_warning() {
    echo "Warning: software HEVC encoding (libx265) runs on the CPU and is MUCH slower than" >&2
    echo "         hardware encoding - often slower than real time, so a long video can take" >&2
    echo "         hours. Quality at a given bitrate also differs from the hardware encoder." >&2
}

# Choose the HEVC encoder and store its ffmpeg name in $video_encoder.
#   -E / -S given : use exactly that (an unusable hardware choice is an error, never a silent fallback)
#   otherwise     : find the hardware encoders that really work; one is used silently, several
#                   are offered as a menu (or the first is used with -s); none triggers the
#                   software prompt below
# Software (libx265) is never chosen silently: only with -S / -E software, or by answering 'y'.
select_video_encoder() {
    local have_sw_encoder=false
    local enc
    local listed=""
    local working=""
    local working_count=0

    ffmpeg_has_encoder libx265 && have_sw_encoder=true

    if [ -n "$encoder_request" ]; then
        if [ "$encoder_request" = "software" ]; then
            if [ "$have_sw_encoder" != true ]; then
                echo "Error: software encoding needs the libx265 encoder, but this ffmpeg build does not have it." >&2
                echo "       Install a full ffmpeg build (e.g. brew install ffmpeg) and run again." >&2
                exit 1
            fi
            video_encoder="libx265"
            print_software_encoding_warning
            return 0
        fi
        enc=$(encoder_ffmpeg_name "$encoder_request")
        if ! ffmpeg_has_encoder "$enc"; then
            echo "Error: -E $encoder_request needs the $enc encoder, which this ffmpeg build does not have." >&2
            echo "       Check what yours offers with:  ffmpeg -encoders | grep hevc" >&2
            exit 1
        fi
        if ! hardware_encoder_works "$enc"; then
            echo "Error: the $enc encoder is in this ffmpeg build but could not be started." >&2
            echo "       There may be no matching hardware, or its driver may be missing. Use -S for software encoding." >&2
            exit 1
        fi
        video_encoder="$enc"
        if [ "$enc" != "hevc_videotoolbox" ]; then
            echo "Note: $enc support is untested; please check the output file." >&2
        fi
        return 0
    fi

    for enc in $HARDWARE_ENCODERS; do
        ffmpeg_has_encoder "$enc" || continue
        listed="$listed $enc"
        if hardware_encoder_works "$enc"; then
            working="$working $enc"
            working_count=$((working_count + 1))
        fi
    done

    if [ "$working_count" -eq 1 ]; then
        video_encoder=${working# }
        if [ "$video_encoder" != "hevc_videotoolbox" ]; then
            echo "Note: using $(encoder_description "$video_encoder"); please check the output file." >&2
        fi
        return 0
    fi

    if [ "$working_count" -gt 1 ]; then
        local first_working=${working# }
        first_working=${first_working%% *}
        if [ "$silent_mode" = true ]; then
            video_encoder="$first_working"
            echo "Note: several hardware HEVC encoders work (${working# }); using $(encoder_description "$video_encoder"). Choose another with -E." >&2
            return 0
        fi
        echo "More than one hardware HEVC encoder is available:" >&2
        local index=1
        for enc in $working; do
            echo "  $index) $(encoder_description "$enc")" >&2
            index=$((index + 1))
        done
        local choice=""
        read -p "Choose one [1]: " choice
        video_encoder="$first_working"
        if echo "$choice" | grep -qE '^[0-9]+$' && [ "$choice" -ge 1 ] && [ "$choice" -le "$working_count" ]; then
            index=1
            for enc in $working; do
                if [ "$index" -eq "$choice" ]; then
                    video_encoder="$enc"
                fi
                index=$((index + 1))
            done
        fi
        echo "Using $(encoder_description "$video_encoder")." >&2
        if [ "$video_encoder" != "hevc_videotoolbox" ]; then
            echo "Note: please check the output file." >&2
        fi
        return 0
    fi

    # No hardware encoder works.
    local hw_reason
    if [ -z "$listed" ]; then
        hw_reason="this ffmpeg lists none of the hardware HEVC encoders this script knows ($HARDWARE_ENCODERS). It may not be a build for this platform, or was built without them."
    else
        hw_reason="these hardware encoders are in this ffmpeg build but could not be started:${listed}. There may be no matching hardware (for example, some older Intel Macs have no hardware HEVC encoder), or the driver may be missing."
    fi
    echo "Warning: hardware HEVC encoding is not available: $hw_reason" >&2
    if [ "$have_sw_encoder" != true ]; then
        echo "Error: and this ffmpeg has no software HEVC encoder (libx265) either, so it cannot encode HEVC." >&2
        echo "       Install a full ffmpeg build (e.g. brew install ffmpeg) and run again." >&2
        exit 1
    fi

    if [ "$silent_mode" = true ]; then
        echo "Error: not switching to software encoding automatically. Re-run with -S to use" >&2
        echo "       software encoding (libx265), which is much slower." >&2
        exit 1
    fi

    print_software_encoding_warning
    echo "         (Only files whose video must be re-encoded are affected; copied streams are not.)" >&2
    local answer=""
    read -p "Use software encoding (libx265) instead? [y/N]: " answer
    case "$answer" in
        y|Y|yes|Yes)
            video_encoder="libx265"
            ;;
        *)
            echo "Not using software encoding. Nothing was encoded." >&2
            exit 1
            ;;
    esac
}

# The quality check (-V, or -i) is optional: warn, but keep going, if it cannot run.
check_vmaf_support() {
    if [ "$vmaf_check" != true ] && [ "$interactive_review" != true ]; then
        return 0
    fi
    if [ ! -f "$VMAF_COMPARE_SCRIPT" ]; then
        echo "Warning: VMAF_compare_files.sh was not found next to this script ($VMAF_COMPARE_SCRIPT); the quality check will be skipped." >&2
    elif ! ffmpeg_has_filter libvmaf; then
        echo "Warning: this ffmpeg has no libvmaf filter; the VMAF quality check will fail. (Homebrew's ffmpeg includes it.)" >&2
    fi
}

check_required_tools
select_video_encoder
check_vmaf_support

# Create base output directory if specified (this is the parent directory for all outputs)
# Use create_output_directory to ensure it exists with conflict avoidance
if [ -n "$output_dir" ]; then
    # Extract just the directory name from the path for conflict handling
    output_dir_name=$(basename "$output_dir")
    output_dir_parent=$(dirname "$output_dir")
    
    # If output_dir is just a name (no path), use current directory as parent
    if [ "$output_dir_parent" = "." ] || [ "$output_dir_parent" = "$output_dir" ]; then
        output_dir_parent="."
        output_dir_name="$output_dir"
    fi
    
    # Use create_output_directory with conflict avoidance but no timestamp
    output_dir=$(create_output_directory "$output_dir_parent" "$output_dir_name" "false" "true")
fi

# Function to convert time format to seconds
time_to_seconds() {
    echo "$1" | awk -F: '{ if (NF == 3) print ($1 * 3600) + ($2 * 60) + $3; else print ($1 * 60) + $2 }'
}

# Function to format file size
format_size() {
    local size=$1
    if [ -z "$size" ] || ! echo "$size" | grep -qE '^[0-9]+$'; then
        echo "0.0MB"
        return
    fi
    if [ "$size" -gt 1073741824 ]; then
        awk -v size="$size" 'BEGIN { printf "%.1fGB\n", size/1073741824 }'
    else
        awk -v size="$size" 'BEGIN { printf "%.1fMB\n", size/1048576 }'
    fi
}

# Function to format bitrate
format_bitrate() {
    local bps=$1
    echo "$((bps/1000))k"
}

# Function to get video frame rate (uses cached metadata)
get_video_frame_rate() {
    echo "$file_metadata_json" | python3 -c '
import sys, json
try:
    data = json.load(sys.stdin)
    if "streams" in data:
        for stream in data["streams"]:
            if stream.get("codec_type") == "video":
                # Try to get r_frame_rate or avg_frame_rate
                frame_rate = stream.get("r_frame_rate", stream.get("avg_frame_rate", ""))
                if frame_rate:
                    # Parse "num/den" format
                    parts = frame_rate.split("/")
                    if len(parts) == 2:
                        num = float(parts[0])
                        den = float(parts[1])
                        if den > 0:
                            print(num / den)
                            break
except:
    pass
'
}

# Function to convert seconds to frames
seconds_to_frames() {
    local seconds=$1
    local fps=$(get_video_frame_rate)
    if [ -z "$fps" ] || [ "$fps" = "0" ]; then
        # Default to 30 fps if we can't determine
        fps=30
    fi
    # Use awk for floating point calculation
    echo "$seconds $fps" | awk '{printf "%.0f\n", $1 * $2}'
}

# Function to convert frames to seconds
frames_to_seconds() {
    local frames=$1
    local fps=$(get_video_frame_rate)
    if [ -z "$fps" ] || [ "$fps" = "0" ]; then
        # Default to 30 fps if we can't determine
        fps=30
    fi
    # Use awk for floating point calculation
    echo "$frames $fps" | awk '{printf "%.2f\n", $1 / $2}'
}

# Function to check if file exists and is readable
check_file() {
    if [ ! -f "$1" ] || [ ! -r "$1" ]; then
        echo "Error: File '$1' does not exist or is not readable"
        exit 1
    fi
}

# Function to check codec compatibility
check_codec_compatibility() {
    # Uses cached video_codec and audio_codec from fetch_file_metadata
    local container_label="MP4"
    if [ "$output_ext" = "mkv" ]; then
        container_label="MKV"
    fi
    echo "\nCodec Compatibility (${container_label} output):"
    if [ "$video_codec" = "hevc" ]; then
        echo "Video: $video_codec (✓ compatible with ${container_label}, will be copied with -K/-p)"
    elif [ "$video_codec" = "h264" ]; then
        echo "Video: $video_codec (✓ compatible with ${container_label})"
        if [ "$mkv_mode" = true ]; then
            echo "  Note: -K will re-encode H.264 to HEVC at your -b bitrate (not copy)"
        else
            echo "  Note: could be copied with -p, or re-encoded to HEVC"
        fi
    else
        echo "Video: $video_codec (needs transcoding to HEVC/H.264)"
        if [ "$mkv_mode" = true ] || [ "$output_ext" = "mkv" ]; then
            echo "  ★ Good candidate for HEVC re-encode to reduce file size (use -b to set target bitrate)"
        fi
    fi
    
    if [ "$audio_codec" = "aac" ]; then
        echo "Audio: $audio_codec (✓ compatible with ${container_label}, could be copied)"
    elif [ "$output_ext" = "mkv" ]; then
        echo "Audio: $audio_codec (✓ can usually be copied into MKV without transcoding)"
    else
        echo "Audio: $audio_codec (needs transcoding to AAC for MP4)"
        if [ "$maintain_channels" = false ]; then
            echo "  Note: Multichannel audio will be downmixed to stereo AAC (use -m to preserve, or omit -2)"
        elif [ "$stereo_downmix" = false ]; then
            echo "  Note: Multichannel layout will be preserved when transcoding to AAC"
        fi
    fi

    if [ "$file_text_count" -gt 0 ]; then
        echo "\nSubtitle tracks:"
        echo "$file_text_tracks_json" | python3 -c '
import sys, json
mp4_friendly = {"mov_text", "subrip", "srt", "ass", "ssa", "webvtt"}
mkv_mode = sys.argv[1] == "true"
container = "MKV" if mkv_mode else "MP4"
try:
    data = json.load(sys.stdin)
    if "streams" in data:
        streams = sorted(data["streams"], key=lambda x: x["index"])
        for i, stream in enumerate(streams):
            codec = stream.get("codec_name", "unknown")
            lang = stream.get("tags", {}).get("language", "unknown") if stream.get("tags") else "unknown"
            if mkv_mode:
                status = "✓ can be copied into MKV"
            elif codec in mp4_friendly:
                status = "✓ text-based, can convert to mov_text for MP4"
            else:
                status = "bitmap (PGS/VobSub etc.) — needs MKV output (-O mkv or -K) or will be dropped in MP4"
            print(f"  Track {i}: {codec}, Language: {lang} — {status}")
except Exception as e:
    print(f"  Error parsing subtitle info: {e}", file=sys.stderr)
' "$mkv_mode"
    fi
}

# Function to check if streams can be copied
can_copy_streams() {
    local can_copy_video=$([ "$video_codec" = "hevc" ] || [ "$video_codec" = "h264" ] && echo true || echo false)
    local can_copy_audio=$([ "$audio_codec" = "aac" ] && echo true || echo false)
    if [ "$can_copy_video" = true ] || [ "$can_copy_audio" = true ]; then
        echo "true"
    else
        echo "false"
    fi
}

# Menu system using arrays
# Menu items are stored as: "action_id|display_text|handler_function"
menu_items=()

# Summarize what Continue will do (matches compute_encode_options / execution plan)
describe_continue_action() {
    local will_copy_video=false
    local will_copy_audio=false
    local video_action audio_action

    if should_copy_video_stream; then
        will_copy_video=true
    fi
    if [ "$copy_streams" = true ] && [ "$file_audio_count" -gt 0 ]; then
        if [ "$output_ext" = "mkv" ] || [ "$audio_codec" = "aac" ]; then
            will_copy_audio=true
        fi
    fi

    if [ "$will_copy_video" = true ]; then
        video_action="copy ${video_codec} video"
    else
        video_action="encode ${video_codec} to HEVC at ${bitrate}"
    fi
    if [ "$file_audio_count" -eq 0 ]; then
        audio_action=""
    elif [ "$will_copy_audio" = true ]; then
        if [ "$audio_track" = "all" ]; then
            audio_action="copy all audio"
        else
            audio_action="copy audio (${audio_codec})"
        fi
    else
        audio_action="transcode audio to AAC"
    fi

    if [ -n "$audio_action" ]; then
        echo "${video_action}, ${audio_action}"
    else
        echo "${video_action}"
    fi
}

# Initialize menu with base items
init_menu() {
    menu_items=()
    local can_copy_video_compat=$([ "$video_codec" = "hevc" ] || [ "$video_codec" = "h264" ] && echo true || echo false)
    local can_copy_audio_compat=false
    if [ "$audio_codec" = "aac" ] || [ "$output_ext" = "mkv" ]; then
        can_copy_audio_compat=true
    fi
    
    if [ "$copy_streams" = true ]; then
        menu_add "continue" "Continue ($(describe_continue_action))" "menu_action_continue"
        menu_add "disable_copy" "Disable stream copying and transcode all" "menu_action_disable_copy"
    else
        menu_add "continue" "Continue ($(describe_continue_action))" "menu_action_continue"
        menu_add "change_bitrate" "Enter a new bitrate" "menu_action_change_bitrate"
        if [ "$can_copy_video_compat" = true ] || [ "$can_copy_audio_compat" = true ]; then
            menu_add "enable_copy" "Enable stream copying for compatible tracks" "menu_action_enable_copy"
        fi
    fi
    
    # Add conditional items
    if [ "$file_text_count" -gt 1 ] || { [ "$file_text_count" -gt 0 ] && [ -z "$text_track" ]; }; then
        if [ ! -z "$text_track" ] && [ "$text_track" != "all" ]; then
            local current_sub_lang=$(echo "$file_text_tracks_json" | python3 -c '
import sys, json
try:
    data = json.load(sys.stdin)
    if "streams" in data:
        streams = sorted(data["streams"], key=lambda x: x["index"])
        track_idx = int(sys.argv[1]) if len(sys.argv) > 1 else 0
        if track_idx < len(streams):
            lang = streams[track_idx].get("tags", {}).get("language", "unknown") if streams[track_idx].get("tags") else "unknown"
            print(lang)
        else:
            print("unknown")
except:
    print("unknown")
' "${text_track}")
            current_sub_lang=${current_sub_lang:-unknown}
            menu_add "change_text" "Change subtitle track (current: Track ${text_track}, Language: ${current_sub_lang})" "menu_action_change_text"
        else
            menu_add "change_text" "Select subtitle track" "menu_action_change_text"
        fi
    fi

    local selected_audio_channels
    selected_audio_channels=$(get_selected_audio_channels)
    if [ -n "$selected_audio_channels" ] && [ "$selected_audio_channels" -gt 2 ] 2>/dev/null; then
        if [ "$stereo_downmix" = true ] || [ "$maintain_channels" = false ]; then
            menu_add "toggle_audio_layout" "Preserve ${selected_audio_channels}-channel layout (currently: downmixing to stereo)" "menu_action_toggle_audio_layout"
        else
            menu_add "toggle_audio_layout" "Downmix audio to stereo (currently: preserving ${selected_audio_channels} channels)" "menu_action_toggle_audio_layout"
        fi
    fi

    if [ "$output_ext" = "mp4" ] && [ "$mkv_mode" = false ]; then
        menu_add "change_output_format" "Output MKV instead of MP4 (currently: MP4)" "menu_action_set_output_mkv"
    elif [ "$output_ext" = "mkv" ] && [ "$mkv_mode" = false ]; then
        menu_add "change_output_format" "Output MP4 instead of MKV (currently: MKV)" "menu_action_set_output_mp4"
    fi

    if [ "$file_audio_count" -gt 1 ]; then
        if [ ! -z "$audio_track" ]; then
            local current_lang=$(echo "$file_audio_tracks_json" | python3 -c '
import sys, json
try:
    data = json.load(sys.stdin)
    if "streams" in data:
        streams = sorted(data["streams"], key=lambda x: x["index"])
        track_idx = int(sys.argv[1]) if len(sys.argv) > 1 else 0
        if track_idx < len(streams):
            lang = streams[track_idx].get("tags", {}).get("language", "unknown") if streams[track_idx].get("tags") else "unknown"
            print(lang)
        else:
            print("unknown")
except:
    print("unknown")
' "${audio_track}")
            current_lang=${current_lang:-unknown}
            menu_add "change_audio" "Change audio track (current: Track ${audio_track}, Language: ${current_lang})" "menu_action_change_audio"
        else
            menu_add "change_audio" "Select audio track" "menu_action_change_audio"
        fi
    fi
    
    if [ ! -z "$ffmpeg_args" ]; then
        menu_add "ffmpeg_args" "Add/modify additional FFmpeg arguments (current: $ffmpeg_args)" "menu_action_ffmpeg_args"
    else
        menu_add "ffmpeg_args" "Add/modify additional FFmpeg arguments" "menu_action_ffmpeg_args"
    fi
    
    if [ "$keep_resolution" = true ]; then
        menu_add "toggle_resolution" "Switch to scaling (currently keeping original resolution)" "menu_action_toggle_resolution"
    else
        menu_add "toggle_resolution" "Keep original resolution (currently scaling to ${target_resolution})" "menu_action_toggle_resolution"
        menu_add "change_resolution" "Change target resolution (current: ${target_resolution})" "menu_action_change_resolution"
    fi
    
    # Add split duration menu items
    if [ "$split_duration_enabled" = true ]; then
        local duration_display=""
        if [ "$split_duration_unit" = "frames" ]; then
            local seconds_equiv=$(frames_to_seconds "$split_duration_value")
            duration_display="${split_duration_value} frames (~${seconds_equiv}s)"
        else
            duration_display="${split_duration_value} seconds"
        fi
        menu_add "toggle_split" "Disable split output by duration (currently: ${duration_display})" "menu_action_toggle_split"
        menu_add "change_split_duration" "Change split duration (current: ${duration_display})" "menu_action_change_split_duration"
    else
        menu_add "toggle_split" "Enable split output by duration (currently disabled)" "menu_action_toggle_split"
    fi
    
    menu_add "cancel" "Cancel" "menu_action_cancel"
}

# Add a menu item
menu_add() {
    local action_id="$1"
    local display_text="$2"
    local handler_function="$3"
    menu_items=("${menu_items[@]}" "${action_id}|${display_text}|${handler_function}")
}

# Remove a menu item by action_id
menu_remove() {
    local action_id="$1"
    local new_items=()
    for item in "${menu_items[@]}"; do
        local item_action=$(echo "$item" | cut -d'|' -f1)
        if [ "$item_action" != "$action_id" ]; then
            new_items=("${new_items[@]}" "$item")
        fi
    done
    menu_items=("${new_items[@]}")
}

# Display menu with correct numbering
menu_display() {
    local num=1
    for item in "${menu_items[@]}"; do
        local display_text=$(echo "$item" | cut -d'|' -f2)
        echo "${num}) ${display_text}"
        num=$((num + 1))
    done
}

# Get menu item by number
menu_get_item() {
    local choice="$1"
    local num=1
    for item in "${menu_items[@]}"; do
        if [ "$num" -eq "$choice" ]; then
            echo "$item"
            return 0
        fi
        num=$((num + 1))
    done
    return 1
}

# Get max choice number
menu_get_max() {
    echo ${#menu_items[@]}
}

# Menu action handlers
menu_action_continue() {
    return 0  # Signal to break the menu loop
}

menu_action_disable_copy() {
    copy_streams=false
    reexec_script
}

menu_action_change_bitrate() {
    read -p "Enter new bitrate (e.g., 4000k): " new_bitrate
    bitrate=$new_bitrate
    echo "\nRecalculating with new bitrate..."
    reexec_script
}

menu_action_enable_copy() {
    copy_streams=true
    reexec_script
}

menu_action_toggle_audio_layout() {
    if [ "$stereo_downmix" = true ] || [ "$maintain_channels" = false ]; then
        stereo_downmix=false
        maintain_channels=true
        maintain_channels_explicit=true
    else
        stereo_downmix=true
        maintain_channels=false
        maintain_channels_explicit=false
    fi
    reexec_script
}

menu_action_set_output_mkv() {
    output_ext="mkv"
    reexec_script
}

menu_action_set_output_mp4() {
    output_ext="mp4"
    reexec_script
}

menu_action_change_audio() {
    echo "\nAvailable audio tracks:"
    echo "$file_audio_tracks_json" | python3 -c '
import sys, json
try:
    data = json.load(sys.stdin)
    if "streams" in data:
        streams = sorted(data["streams"], key=lambda x: x["index"])
        for i, stream in enumerate(streams):
            index = stream["index"]
            codec = stream.get("codec_name", "unknown")
            channels = stream.get("channels", "unknown")
            lang = stream.get("tags", {}).get("language", "unknown") if stream.get("tags") else "unknown"
            print(f"{i}: {codec}, {channels} channels, Language: {lang}")
except json.JSONDecodeError:
    pass
except Exception as e:
    print(f"Error parsing audio information: {str(e)}", file=sys.stderr)
'
    read -p "Enter audio track number (or 'all' for all tracks): " selected_track
    audio_track=$selected_track
    reexec_script
}

menu_action_change_text() {
    echo "\nAvailable subtitle/text tracks:"
    echo "$file_text_tracks_json" | python3 -c '
import sys, json
try:
    data = json.load(sys.stdin)
    if "streams" in data:
        streams = sorted(data["streams"], key=lambda x: x["index"])
        for i, stream in enumerate(streams):
            codec = stream.get("codec_name", "unknown")
            lang = stream.get("tags", {}).get("language", "unknown") if stream.get("tags") else "unknown"
            title = stream.get("tags", {}).get("title", "") if stream.get("tags") else ""
            title_str = f", Title: {title}" if title else ""
            print(f"{i}: {codec}, Language: {lang}{title_str}")
except json.JSONDecodeError:
    pass
except Exception as e:
    print(f"Error parsing subtitle information: {str(e)}", file=sys.stderr)
'
    read -p "Enter subtitle track number (or 'all' for all tracks, or 'none' to exclude): " selected_track
    if [ "$selected_track" = "none" ]; then
        text_track=""
    else
        text_track=$selected_track
    fi
    reexec_script
}

menu_action_ffmpeg_args() {
    echo "\nExample: -loglevel error -stats (reduces output but keeps progress bar)"
    read -p "Enter additional FFmpeg arguments (or 'clear' to remove): " new_args
    if [ "$new_args" = "clear" ]; then
        ffmpeg_args=""
    else
        ffmpeg_args="$new_args"
    fi
    reexec_script
}

menu_action_toggle_resolution() {
    if [ "$keep_resolution" = true ]; then
        keep_resolution=false
    else
        keep_resolution=true
    fi
    reexec_script
}

menu_action_change_resolution() {
    echo "\nCurrent target resolution: $target_resolution"
    echo "Examples: 1920x1080, 3840x2160, 1280x720"
    read -p "Enter new target resolution (WIDTHxHEIGHT): " new_resolution
    if echo "$new_resolution" | grep -qE '^[0-9]+x[0-9]+$'; then
        target_resolution="$new_resolution"
        echo "\nRecalculating with new target resolution..."
        reexec_script
    else
        echo "Invalid format. Please use WIDTHxHEIGHT (e.g., 1920x1080)"
    fi
}

menu_action_toggle_split() {
    if [ "$split_duration_enabled" = true ]; then
        split_duration_enabled=false
    else
        split_duration_enabled=true
    fi
    reexec_script
}

menu_action_change_split_duration() {
    echo "\nCurrent split duration: ${split_duration_value} ${split_duration_unit}"
    echo "Enter duration in seconds (e.g., 120) or frames (e.g., 3000f)"
    read -p "Enter new split duration: " new_duration
    if echo "$new_duration" | grep -qE '^[0-9]+f?$'; then
        if echo "$new_duration" | grep -qE 'f$'; then
            split_duration_unit="frames"
            split_duration_value=$(echo "$new_duration" | sed 's/f$//')
        else
            split_duration_unit="seconds"
            split_duration_value="$new_duration"
        fi
        reexec_script
    else
        echo "Invalid format. Please enter a number (for seconds) or a number followed by 'f' (for frames)"
    fi
}

menu_action_cancel() {
    echo "Operation cancelled."
    exit 0
}

# Add these variables at the top with other global variables
video_codec=""
audio_codec=""
# Cached metadata variables
file_metadata_json=""
file_duration=""
file_video_bitrate=""
file_video_stream_bitrate=""
file_input_bytes=""
file_resolution=""
file_audio_tracks_json=""
file_audio_count=0
file_text_tracks_json=""
file_text_count=0
file_other_stream_count=0
# Store input files for menu action handlers
input_files=()

# Function to fetch all file metadata in one ffprobe call
fetch_file_metadata() {
    local file="$1"
    
    # Get all metadata in one comprehensive JSON call
    file_metadata_json=$(ffprobe -v quiet -show_entries format=duration,bit_rate:stream=index,codec_type,codec_name,width,height,sample_rate,channels,channel_layout,bit_rate:stream_tags=language,title -of json "$file" 2>/dev/null)
    
    if [ -z "$file_metadata_json" ]; then
        echo "Error: Failed to read file metadata from '$file'"
        exit 1
    fi
    
    # Extract video codec and resolution
    video_codec=$(echo "$file_metadata_json" | python3 -c '
import sys, json
try:
    data = json.load(sys.stdin)
    if "streams" in data:
        for stream in data["streams"]:
            if stream.get("codec_type") == "video":
                print(stream.get("codec_name", ""))
                break
except:
    pass
')
    
    if [ -z "$video_codec" ]; then
        echo "Error: No video track found in '$file'"
        exit 1
    fi
    
    # Extract resolution
    file_resolution=$(echo "$file_metadata_json" | python3 -c '
import sys, json
try:
    data = json.load(sys.stdin)
    if "streams" in data:
        for stream in data["streams"]:
            if stream.get("codec_type") == "video":
                width = stream.get("width", "")
                height = stream.get("height", "")
                if width and height:
                    print(f"{width},{height}")
                break
except:
    pass
')
    
    # Extract duration and format bitrate
    file_duration=$(echo "$file_metadata_json" | python3 -c '
import sys, json
try:
    data = json.load(sys.stdin)
    if "format" in data:
        print(data["format"].get("duration", ""))
except:
    pass
')
    
    file_video_bitrate=$(echo "$file_metadata_json" | python3 -c '
import sys, json
try:
    data = json.load(sys.stdin)
    if "format" in data:
        print(data["format"].get("bit_rate", ""))
except:
    pass
')

    file_video_stream_bitrate=$(echo "$file_metadata_json" | python3 -c '
import sys, json
try:
    data = json.load(sys.stdin)
    if "streams" in data:
        for stream in data["streams"]:
            if stream.get("codec_type") == "video":
                print(stream.get("bit_rate", "") or "")
                break
except:
    pass
')

    if [ -f "$file" ]; then
        file_input_bytes=$(stat -f %z "$file" 2>/dev/null || stat -c %s "$file" 2>/dev/null)
    else
        file_input_bytes=""
    fi
    
    # Extract audio tracks JSON (for reuse)
    file_audio_tracks_json=$(echo "$file_metadata_json" | python3 -c '
import sys, json
try:
    data = json.load(sys.stdin)
    audio_streams = []
    if "streams" in data:
        for stream in data["streams"]:
            if stream.get("codec_type") == "audio":
                audio_streams.append(stream)
    result = {"streams": audio_streams}
    print(json.dumps(result))
except:
    print("{\"streams\": []}")
')
    
    # Count audio tracks
    file_audio_count=$(echo "$file_audio_tracks_json" | python3 -c '
import sys, json
try:
    data = json.load(sys.stdin)
    if "streams" in data:
        print(len(data["streams"]))
    else:
        print(0)
except:
    print(0)
')
    
    # Extract audio codec for the selected track (if any)
    if [ "$file_audio_count" -gt 0 ] && [ ! -z "${audio_track:-}" ] && [ "$audio_track" != "all" ]; then
        audio_codec=$(echo "$file_audio_tracks_json" | python3 -c '
import sys, json
try:
    data = json.load(sys.stdin)
    if "streams" in data:
        streams = sorted(data["streams"], key=lambda x: x["index"])
        track_idx = int(sys.argv[1]) if len(sys.argv) > 1 else 0
        if track_idx < len(streams):
            print(streams[track_idx].get("codec_name", ""))
except:
    pass
' "${audio_track:-0}")
    elif [ "$file_audio_count" -gt 0 ]; then
        # Default to first audio track
        audio_codec=$(echo "$file_audio_tracks_json" | python3 -c '
import sys, json
try:
    data = json.load(sys.stdin)
    if "streams" in data:
        streams = sorted(data["streams"], key=lambda x: x["index"])
        if len(streams) > 0:
            print(streams[0].get("codec_name", ""))
except:
    pass
')
    else
        audio_codec=""
    fi

    # Extract subtitle/text tracks JSON
    file_text_tracks_json=$(echo "$file_metadata_json" | python3 -c '
import sys, json
try:
    data = json.load(sys.stdin)
    subtitle_streams = []
    if "streams" in data:
        for stream in data["streams"]:
            if stream.get("codec_type") == "subtitle":
                subtitle_streams.append(stream)
    result = {"streams": subtitle_streams}
    print(json.dumps(result))
except:
    print("{\"streams\": []}")
')

    file_text_count=$(echo "$file_text_tracks_json" | python3 -c '
import sys, json
try:
    data = json.load(sys.stdin)
    if "streams" in data:
        print(len(data["streams"]))
    else:
        print(0)
except:
    print(0)
')

    file_other_stream_count=$(echo "$file_metadata_json" | python3 -c '
import sys, json
try:
    data = json.load(sys.stdin)
    count = 0
    if "streams" in data:
        for stream in data["streams"]:
            if stream.get("codec_type") not in ("video", "audio", "subtitle"):
                count += 1
    print(count)
except:
    print(0)
')
}

# Function to get file information
get_file_info() {
    local file="$1"
    
    # Fetch all metadata in one call
    fetch_file_metadata "$file"
    
    echo "\nFile Information for: $(basename "$file")"
    echo "Video Codec: $video_codec"
    echo "Resolution: $file_resolution"
    
    # Try to get or calculate video bitrate
    if [ ! -z "$file_video_bitrate" ] && [ "$file_video_bitrate" != "N/A" ] && [ "$file_video_bitrate" != "0" ]; then
        echo "Video Bitrate: $(format_bitrate $file_video_bitrate)"
    else
        # Try to calculate from file size and duration
        local filesize=$(stat -f %z "$file")
        if [ ! -z "$file_duration" ] && [ ! -z "$filesize" ] && [ "$file_duration" != "N/A" ]; then
            local duration_int=${file_duration%.*}
            local calculated_bitrate=$((filesize * 8 / duration_int))
            echo "Video Bitrate (approximate): $(format_bitrate $calculated_bitrate)"
        else
            echo "Video Bitrate: unknown"
        fi
    fi
    
    echo "\nAudio Tracks: $file_audio_count"
    if [ "$file_audio_count" -gt 0 ] 2>/dev/null; then
        echo "$file_audio_tracks_json" | python3 -c '
import sys, json
try:
    data = json.load(sys.stdin)
    if "streams" in data:
        # Sort streams by index to ensure consistent order
        streams = sorted(data["streams"], key=lambda x: x["index"])
        for i, stream in enumerate(streams):
            index = stream["index"]
            codec = stream.get("codec_name", "unknown")
            channels = stream.get("channels", "unknown")
            bitrate = stream.get("bit_rate", "unknown")
            if bitrate != "unknown" and bitrate:
                bitrate = f"{int(bitrate)/1000:.0f}k"
            lang = stream.get("tags", {}).get("language", "unknown") if stream.get("tags") else "unknown"
            # Display 0-based index but store actual index
            print(f"Track {i}: {codec}, {channels} channels, {bitrate}, Language: {lang}")
except json.JSONDecodeError:
    pass
except Exception as e:
    print(f"Error parsing audio information: {str(e)}", file=sys.stderr)
'
    fi

    echo "\nSubtitle/Text Tracks: $file_text_count"
    if [ "$file_text_count" -gt 0 ] 2>/dev/null; then
        echo "$file_text_tracks_json" | python3 -c '
import sys, json
try:
    data = json.load(sys.stdin)
    if "streams" in data:
        streams = sorted(data["streams"], key=lambda x: x["index"])
        for i, stream in enumerate(streams):
            codec = stream.get("codec_name", "unknown")
            lang = stream.get("tags", {}).get("language", "unknown") if stream.get("tags") else "unknown"
            title = stream.get("tags", {}).get("title", "") if stream.get("tags") else ""
            title_str = f", Title: {title}" if title else ""
            print(f"Track {i}: {codec}, Language: {lang}{title_str}")
except Exception as e:
    print(f"Error parsing subtitle information: {str(e)}", file=sys.stderr)
'
    fi

    if [ "$file_other_stream_count" -gt 0 ] 2>/dev/null; then
        echo "\nOther streams (menu/data/attachments): $file_other_stream_count (not included in output)"
    fi

    echo "\nOutput container: .${output_ext}"
    if [ "$mkv_mode" = true ]; then
        echo "Blu-ray preset (-K): keep chapters, copy audio/subs, HEVC video copied, H.264 re-encoded at -b"
    fi
    
    if [ ! -z "$file_duration" ]; then
        echo "\nDuration: $(echo "$file_duration" | awk '{printf "%.2f seconds\n", $1}')"
    fi
}

# After parsing arguments, add this function:
get_english_audio_track() {
    # Uses cached file_audio_tracks_json from fetch_file_metadata
    local eng_track=$(echo "$file_audio_tracks_json" | python3 -c '
import sys, json
try:
    data = json.load(sys.stdin)
    if "streams" in data:
        streams = sorted(data["streams"], key=lambda x: x["index"])
        for i, stream in enumerate(streams):
            lang = stream.get("tags", {}).get("language", "").lower() if stream.get("tags") else ""
            if lang == "eng" or lang == "en":
                print(i)  # Print 0-based index
                break
except:
    pass
')
    echo "$eng_track"
}

# Note: get_english_audio_track will be called after metadata is fetched for each file

# Add function to get audio sample rate (uses cached metadata)
get_audio_sample_rate() {
    local track="${1:-0}"
    echo "$file_audio_tracks_json" | python3 -c '
import sys, json
try:
    data = json.load(sys.stdin)
    if "streams" in data:
        streams = sorted(data["streams"], key=lambda x: x["index"])
        track_idx = int(sys.argv[1]) if len(sys.argv) > 1 else 0
        if track_idx < len(streams):
            print(streams[track_idx].get("sample_rate", ""))
except:
    pass
' "$track"
}

get_audio_channels() {
    local track="${1:-0}"
    echo "$file_audio_tracks_json" | python3 -c '
import sys, json
try:
    data = json.load(sys.stdin)
    if "streams" in data:
        streams = sorted(data["streams"], key=lambda x: x["index"])
        track_idx = int(sys.argv[1]) if len(sys.argv) > 1 else 0
        if track_idx < len(streams):
            print(streams[track_idx].get("channels", "2"))
except:
    print("2")
' "$track"
}

# Channel count for the currently selected audio track(s)
get_selected_audio_channels() {
    if [ "$file_audio_count" -eq 0 ]; then
        return 0
    fi
    if [ "$audio_track" = "all" ]; then
        echo "$file_audio_tracks_json" | python3 -c '
import sys, json
try:
    data = json.load(sys.stdin)
    max_ch = 0
    if "streams" in data:
        for stream in data["streams"]:
            ch = int(stream.get("channels", 2) or 2)
            if ch > max_ch:
                max_ch = ch
    print(max_ch)
except:
    print("0")
'
    else
        get_audio_channels "${audio_track:-0}"
    fi
}

# Set maintain_channels from explicit flags, -K preset, or multichannel auto-detect
apply_audio_channel_defaults() {
    if [ "$stereo_downmix" = true ]; then
        maintain_channels=false
        return 0
    fi
    if [ "$maintain_channels_explicit" = true ]; then
        maintain_channels=true
        return 0
    fi
    if [ "$mkv_mode" = true ]; then
        maintain_channels=true
        return 0
    fi

    local channels
    channels=$(get_selected_audio_channels)
    if [ -n "$channels" ] && [ "$channels" -gt 2 ] 2>/dev/null; then
        maintain_channels=true
    else
        maintain_channels=false
    fi
}

describe_audio_layout() {
    local channels
    channels=$(get_selected_audio_channels)
    if [ -z "$channels" ] || [ "$channels" -le 2 ] 2>/dev/null; then
        if [ "$stereo_downmix" = true ]; then
            echo "stereo (downmix forced with -2)"
        else
            echo "stereo"
        fi
    elif [ "$stereo_downmix" = true ] || [ "$maintain_channels" = false ]; then
        echo "downmix to stereo (from ${channels} channels)"
    else
        echo "preserve ${channels}-channel layout"
    fi
}

# Build subtitle map and codec options for ffmpeg
build_subtitle_opts() {
    subtitle_map=""
    subtitle_codec_opt=""

    if [ -z "$text_track" ] || [ "$file_text_count" -eq 0 ]; then
        return 0
    fi

    if [ "$text_track" = "all" ]; then
        subtitle_map="-map 0:s"
    else
        subtitle_map="-map 0:s:$text_track"
    fi

    if [ "$output_ext" = "mkv" ] || [ "$copy_streams" = true ]; then
        subtitle_codec_opt="-c:s copy"
    else
        subtitle_codec_opt="-c:s mov_text"
    fi
}

# Add function to get video resolution (uses cached metadata, kept for compatibility)
get_video_resolution() {
    echo "$file_resolution"
}

# Add this function after get_audio_sample_rate():
preview_ffmpeg_command() {
    local input="$1"
    local output="$2"
    local command="ffmpeg -i \"$input\" -map 0:v:0 $audio_map $subtitle_map $video_codec_opt $video_filter $audio_codec_opt $subtitle_codec_opt ${ffmpeg_args:+$ffmpeg_args }\"$output\""
    if [ "$keep_chapters" = false ]; then
        command="ffmpeg -i \"$input\" -map 0:v:0 $audio_map $subtitle_map -map_chapters -1 -map_metadata -1 $video_codec_opt $video_filter $audio_codec_opt $subtitle_codec_opt ${ffmpeg_args:+$ffmpeg_args }\"$output\""
    fi
    
    echo "\nExecuting in 3 seconds:"
    echo "$command"
    echo ""
    sleep 1
    echo "3..."
    sleep 1
    echo "2..."
    sleep 1
    echo "1..."
    sleep 1
}

# Function to set audio codec options
set_audio_codec_opts() {
    local track_for_meta="${audio_track:-0}"
    if [ "$audio_track" = "all" ]; then
        track_for_meta="0"
    fi

    # Get original sample rate and channel count (uses cached metadata)
    local sample_rate=$(get_audio_sample_rate "$track_for_meta")
    local channels=$(get_audio_channels "$track_for_meta")

    # Keep 44.1k or 48k, otherwise convert to 48k
    if [ "$sample_rate" = "44100" ] || [ "$sample_rate" = "48000" ]; then
        local target_rate="$sample_rate"
    else
        local target_rate="48000"
    fi

    local audio_bitrate="256k"
    if [ "$maintain_channels" = true ]; then
        if [ "$channels" -ge 6 ] 2>/dev/null; then
            audio_bitrate="384k"
        elif [ "$channels" -gt 2 ] 2>/dev/null; then
            audio_bitrate="320k"
        fi
        echo "-ar $target_rate -acodec aac -b:a $audio_bitrate"
    else
        echo "-ar $target_rate -acodec aac -ac 2 -b:a 256k"
    fi
}

# Output filename stem: add -reencoded when container extension unchanged (avoid overwriting input)
get_output_stem_for_file() {
    local file="$1"
    local name ext stem ext_lower out_lower

    name=$(basename "${file}")
    ext="${name##*.}"
    stem="${name%.*}"
    if [ "$ext" = "$name" ]; then
        ext=""
    fi
    ext_lower=$(printf '%s' "$ext" | tr '[:upper:]' '[:lower:]')
    out_lower=$(printf '%s' "$output_ext" | tr '[:upper:]' '[:lower:]')
    if [ "$ext_lower" = "$out_lower" ]; then
        printf '%s-reencoded' "$stem"
    else
        printf '%s' "$stem"
    fi
}

# Resolve planned output path for a single input (non-split)
get_output_path_for_file() {
    local file="$1"
    local input_base
    input_base=$(get_output_stem_for_file "$file")
    if [ -n "$output_dir" ]; then
        echo "$output_dir/${input_base}.${output_ext}"
    else
        echo "$(dirname "${file}")/${input_base}.${output_ext}"
    fi
}

build_video_filter() {
    if [ "$keep_resolution" = true ]; then
        video_filter="-pix_fmt yuv420p"
    else
        input_width=$(echo "$file_resolution" | cut -d',' -f1)
        input_height=$(echo "$file_resolution" | cut -d',' -f2)
        target_width=$(echo "$target_resolution" | cut -d'x' -f1)
        target_height=$(echo "$target_resolution" | cut -d'x' -f2)
        if [ "$input_width" -gt "$target_width" ] || [ "$input_height" -gt "$target_height" ]; then
            video_filter="-vf scale=${target_width}:${target_height}:force_original_aspect_ratio=decrease,pad=${target_width}:${target_height}:(ow-iw)/2:(oh-ih)/2 -pix_fmt yuv420p"
        else
            video_filter="-pix_fmt yuv420p"
        fi
    fi
}

compute_encode_options() {
    build_video_filter
    has_audio=$file_audio_count

    if [ "$has_audio" -gt 0 ]; then
        if [ "$audio_track" = "all" ]; then
            audio_map="-map 0:a"
        elif [ ! -z "$audio_track" ]; then
            audio_map="-map 0:a:$audio_track"
        else
            audio_map="-map 0:a:0"
        fi
    else
        audio_map=""
    fi

    build_subtitle_opts

    if should_copy_video_stream; then
        video_codec_opt="-c:v copy"
    else
        local hevc_encoder="${video_encoder:-hevc_videotoolbox}"
        if [ "$output_ext" = "mkv" ]; then
            video_codec_opt="-c:v $hevc_encoder -b:v $bitrate"
        else
            video_codec_opt="-c:v $hevc_encoder -tag:v hvc1 -b:v $bitrate"
        fi
    fi

    if [ "$has_audio" -gt 0 ]; then
        if [ "$copy_streams" = true ] && { [ "$output_ext" = "mkv" ] || [ "$audio_codec" = "aac" ]; }; then
            audio_codec_opt="-c:a copy"
        else
            audio_codec_opt=$(set_audio_codec_opts)
        fi
    else
        audio_codec_opt=""
    fi
}

describe_plan_video_action() {
    if should_copy_video_stream; then
        echo "Copy ${video_codec} video stream (no re-encode; -b does not apply to video)"
    else
        echo "Encode ${video_codec} to HEVC with $(encoder_description "${video_encoder:-hevc_videotoolbox}") at ${bitrate}"
        if [ "$output_ext" = "mp4" ]; then
            echo "  MP4 tag: hvc1"
        fi
        if [ "$mkv_mode" = true ] && [ "$video_codec" = "h264" ]; then
            echo "  Blu-ray preset: H.264 re-encoded to HEVC (use -p without -K to copy H.264 instead)"
        fi
    fi
}

describe_plan_audio_action() {
    if [ "$file_audio_count" -eq 0 ]; then
        echo "No audio"
        return
    fi
    if [ "$audio_track" = "all" ]; then
        echo "Include all ${file_audio_count} audio tracks"
    else
        echo "Audio track ${audio_track:-0}"
    fi
    if [ "$copy_streams" = true ] && { [ "$output_ext" = "mkv" ] || [ "$audio_codec" = "aac" ]; }; then
        echo "  -> Copy (${audio_codec})"
    elif [ "$has_audio" -gt 0 ]; then
        echo "  -> Transcode to AAC ($(describe_audio_layout))"
        echo "  -> Options: $(set_audio_codec_opts)"
    fi
}

describe_plan_subtitle_action() {
    if [ -z "$text_track" ] || [ "$file_text_count" -eq 0 ]; then
        echo "No subtitles"
        return
    fi
    if [ "$text_track" = "all" ]; then
        echo "Include all ${file_text_count} subtitle tracks"
    else
        echo "Subtitle track ${text_track}"
    fi
    if [ "$output_ext" = "mkv" ] || [ "$copy_streams" = true ]; then
        echo "  -> Copy subtitle streams"
    else
        echo "  -> Convert to mov_text (MP4)"
    fi
}

# Print projected output size with per-stream breakdown (requires fetch_file_metadata + compute_encode_options)
print_output_size_estimate() {
    local file="$1"
    local mode="${2:-full}"
    local copy_video_flag=0
    if should_copy_video_stream; then
        copy_video_flag=1
    fi
    local copy_audio_flag=0
    if [ "$copy_streams" = true ] && [ "$file_audio_count" -gt 0 ]; then
        if [ "$output_ext" = "mkv" ] || [ "$audio_codec" = "aac" ]; then
            copy_audio_flag=1
        fi
    fi

    local size_py
    # (X's must be last: macOS mktemp does not randomize a template with a suffix after them.)
    size_py=$(mktemp "${TMPDIR:-/tmp}/hevc_size_estimate.XXXXXX") || {
        echo "Error: failed to create temp file for size estimate" >&2
        return 1
    }
    cat <<'PYEOF' > "$size_py"
import sys, json

def fmt_size(num_bytes):
    num_bytes = int(num_bytes)
    if num_bytes >= 1073741824:
        return f"{num_bytes / 1073741824:.1f}GB"
    return f"{num_bytes / 1048576:.1f}MB"

def parse_bitrate_bps(rate_str):
    rate_str = (rate_str or "").strip().lower()
    if not rate_str:
        return 0
    if rate_str.endswith("k"):
        return int(float(rate_str[:-1]) * 1000)
    if rate_str.endswith("m"):
        return int(float(rate_str[:-1]) * 1000000)
    return int(float(rate_str))

def stream_bitrate_bps(stream):
    br = stream.get("bit_rate")
    if br and str(br).isdigit() and int(br) > 0:
        return int(br)
    codec = (stream.get("codec_name") or "").lower()
    channels = int(stream.get("channels") or 2)
    sample_rate = int(stream.get("sample_rate") or 48000)
    if "pcm" in codec:
        return sample_rate * channels * 16
    if codec in ("ac3", "eac3", "truehd"):
        if channels >= 6:
            return 640000
        return 192000
    if codec == "dts":
        return 1536000 if channels >= 6 else 768000
    return 0

def aac_transcode_bps(channels):
    if channels >= 6:
        return 384000
    if channels > 2:
        return 320000
    return 256000

def track_label(stream, idx):
    lang = "unknown"
    if stream.get("tags"):
        lang = stream["tags"].get("language", lang)
    codec = stream.get("codec_name", "unknown")
    ch = stream.get("channels", "?")
    return f"Track {idx} ({lang}, {codec}, {ch}ch)"

def label_col(text, width=12):
    return (text + ":").ljust(width)

duration = float(sys.argv[1] or 0)
target_bps = parse_bitrate_bps(sys.argv[2])
audio_track = sys.argv[3]
text_track = sys.argv[4]
copy_video = sys.argv[5] == "1"
copy_audio = sys.argv[6] == "1"
video_codec = sys.argv[7]
video_stream_bps = int(sys.argv[8] or 0)
input_bytes = int(sys.argv[9] or 0)
maintain_channels = sys.argv[10] == "1"
mode = sys.argv[11] if len(sys.argv) > 11 else "full"

data = json.load(sys.stdin)
streams = data.get("streams", [])
audio_streams = sorted([s for s in streams if s.get("codec_type") == "audio"], key=lambda x: x["index"])
sub_streams = sorted([s for s in streams if s.get("codec_type") == "subtitle"], key=lambda x: x["index"])

if audio_track == "all":
    selected_audio = list(enumerate(audio_streams))
elif audio_track:
    idx = int(audio_track)
    selected_audio = [(idx, audio_streams[idx])] if idx < len(audio_streams) else []
else:
    selected_audio = [(0, audio_streams[0])] if audio_streams else []

if text_track == "all":
    selected_subs = list(enumerate(sub_streams))
elif text_track:
    idx = int(text_track)
    selected_subs = [(idx, sub_streams[idx])] if idx < len(sub_streams) else []
else:
    selected_subs = []

lines = []
total = 0

if copy_video:
    vbps = video_stream_bps or stream_bitrate_bps(next((s for s in streams if s.get("codec_type") == "video"), {}))
    if not vbps and input_bytes:
        vbps = int((input_bytes * 8) / max(duration, 1) * 0.55)
    video_bytes = int(duration * vbps / 8) if vbps else 0
    video_note = f"copy {video_codec}"
    if not vbps:
        video_note += " (bitrate unknown)"
else:
    video_bytes = int(duration * target_bps / 8 * 1.05)
    video_note = f"encode HEVC @ {sys.argv[2]}"
total += video_bytes
lines.append(("Video", video_bytes, video_note, None))

audio_total = 0
audio_details = []
for idx, stream in selected_audio:
    channels = int(stream.get("channels") or 2)
    if copy_audio:
        bps = stream_bitrate_bps(stream)
        action = "copy"
    else:
        bps = aac_transcode_bps(channels) if maintain_channels else 256000
        action = "transcode AAC"
    track_bytes = int(duration * bps / 8) if bps else 0
    audio_total += track_bytes
    audio_details.append((track_label(stream, idx), track_bytes, action, bps))
total += audio_total
lines.append(("Audio", audio_total, f"{len(audio_details)} track(s)", audio_details))

sub_total = 0
sub_details = []
for idx, stream in selected_subs:
    bps = stream_bitrate_bps(stream)
    if not bps:
        bps = 50000
    track_bytes = int(duration * bps / 8)
    sub_total += track_bytes
    note = "copy (~estimate)" if not stream.get("bit_rate") else "copy"
    sub_details.append((track_label(stream, idx), track_bytes, note, bps))
total += sub_total
if selected_subs:
    lines.append(("Subtitles", sub_total, f"{len(sub_details)} track(s)", sub_details))

overhead = int(total * 0.03) if total else 0
total += overhead

if mode == "total_only":
    print(total)
else:
    print("")
    print("PROJECTED OUTPUT SIZE (approximate)")
    print("----------------------------------------")
    for name, nbytes, note, details in lines:
        print(f"{label_col(name)} {fmt_size(nbytes):>8}  - {note}")
        if details:
            for label, tbytes, action, bps in details:
                br = f"{bps // 1000}k" if bps else "?"
                print("  %s: %8s  (%s, ~%s)" % (label, fmt_size(tbytes), action, br))
    print(f"{label_col('Mux overhead')} {fmt_size(overhead):>8}  - container/metadata")
    print(f"{label_col('TOTAL')} {fmt_size(total):>8}")
    if input_bytes:
        saved = input_bytes - total
        sign = "saves" if saved > 0 else "grows by"
        print(f"{label_col('Source file')} {fmt_size(input_bytes):>8}")
        print(f"{label_col('vs source')} {sign} {fmt_size(abs(saved))}")
PYEOF
    echo "$file_metadata_json" | python3 "$size_py" "$file_duration" "$bitrate" "${audio_track:-0}" "${text_track}" "$copy_video_flag" "$copy_audio_flag" "$video_codec" "${file_video_stream_bitrate:-0}" "${file_input_bytes:-0}" "$([ "$maintain_channels" = true ] && echo 1 || echo 0)" "$mode"
    rm -f "$size_py"
}

format_ffmpeg_command_string() {
    local input="$1"
    local output="$2"
    local chapter_maps=""
    if [ "$keep_chapters" = false ]; then
        chapter_maps="-map_chapters -1 -map_metadata -1 "
    fi
    echo "ffmpeg -i \"$input\" -map 0:v:0 ${audio_map} ${subtitle_map} ${chapter_maps}${video_codec_opt} ${video_filter} ${audio_codec_opt} ${subtitle_codec_opt}${ffmpeg_args:+$ffmpeg_args } \"$output\""
}

show_execution_plan() {
    local file="$1"
    local planned_output

    compute_encode_options

    echo "\n========================================"
    echo "EXECUTION PLAN"
    echo "========================================"
    echo "Input:     $(basename "$file")"
    if [ "$split_duration_enabled" = true ]; then
        echo "Output:    Split segments (.${output_ext}) under output directory"
    else
        planned_output=$(get_output_path_for_file "$file")
        echo "Output:    $planned_output"
    fi
    echo "Container: .${output_ext}"
    if [ "$mkv_mode" = true ]; then
        echo "Preset:    Blu-ray (-K) — copy compatible streams, re-encode video if needed"
    fi
    echo "Stream copy mode (-p): $copy_streams"
    echo ""
    echo "Video (source: ${video_codec}, ${file_resolution}):"
    describe_plan_video_action | sed 's/^/  /'
    echo ""
    echo "Resolution / pixel format:"
    if [ "$keep_resolution" = true ]; then
        echo "  Keep original resolution, yuv420p"
    else
        echo "  Fit within ${target_resolution} (scale down only if larger)"
    fi
    echo ""
    echo "Audio:"
    describe_plan_audio_action | sed 's/^/  /'
    echo ""
    echo "Subtitles:"
    describe_plan_subtitle_action | sed 's/^/  /'
    echo ""
    if [ "$keep_chapters" = true ]; then
        echo "Chapters: keep"
    elif [ "$mkv_mode" = true ]; then
        echo "Chapters: strip (use -c to keep; -K normally enables -c automatically)"
    else
        echo "Chapters: strip (use -c to keep chapter markers)"
    fi
    if [ "$split_duration_enabled" = true ]; then
        echo "Split:     ${split_duration_value} ${split_duration_unit}"
    fi
    if [ ! -z "$ffmpeg_args" ]; then
        echo "Extra FFmpeg args: $ffmpeg_args"
    fi
    if [ "$split_duration_enabled" = false ]; then
        echo ""
        echo "Representative FFmpeg command:"
        format_ffmpeg_command_string "$file" "$(get_output_path_for_file "$file")"
    fi
    print_output_size_estimate "$file"
    echo "========================================"
}

run_configuration_menu() {
    while true; do
        init_menu
        echo "\nConfigure settings:"
        menu_display
        max_choice=$(menu_get_max)
        read -p "Enter your choice (1-$max_choice): " choice
        if ! echo "$choice" | grep -qE '^[0-9]+$' || [ "$choice" -lt 1 ] || [ "$choice" -gt "$max_choice" ]; then
            echo "Invalid choice. Please enter 1-$max_choice."
            continue
        fi
        selected_item=$(menu_get_item "$choice")
        if [ $? -ne 0 ]; then
            echo "Invalid choice. Please enter 1-$max_choice."
            continue
        fi
        handler_function=$(echo "$selected_item" | cut -d'|' -f3)
        if $handler_function; then
            break
        fi
    done
}

# Quick VMAF check after encode (stills from source vs output)
run_vmaf_post_encode_check() {
    local source_file="$1"
    local encoded_file="$2"

    if [ ! -f "$VMAF_COMPARE_SCRIPT" ]; then
        echo "Warning: VMAF script not found at $VMAF_COMPARE_SCRIPT"
        return 1
    fi
    if [ ! -f "$encoded_file" ]; then
        echo "Warning: Encoded output not found for VMAF check: $encoded_file"
        return 1
    fi

    # A fresh folder per check (macOS mktemp cannot randomize a name ending in .csv, so a
    # second check would fail with "File exists"). The report stays in it for you to open.
    local vmaf_dir vmaf_csv
    vmaf_dir=$(mktemp -d "${TMPDIR:-/tmp}/vmaf_encode_check.XXXXXX") || {
        echo "Warning: could not create a temp folder for the VMAF report"
        return 1
    }
    vmaf_csv="$vmaf_dir/vmaf_report.csv"
    echo ""
    echo "Running quick VMAF quality check (${vmaf_stills} stills)..."
    local vmaf_output
    vmaf_output=$("$VMAF_COMPARE_SCRIPT" -s "$source_file" "$encoded_file" "$vmaf_csv" "$vmaf_stills" 2>&1) || {
        echo "$vmaf_output"
        echo "Warning: VMAF check failed or produced no comparable frames"
        rm -rf "$vmaf_dir"
        return 1
    }
    echo "$vmaf_output" | grep -v '^VMAF_SUMMARY '

    local vmaf_summary vmaf_mean
    vmaf_summary=$(echo "$vmaf_output" | grep '^VMAF_SUMMARY ' | tail -1)
    vmaf_mean=$(echo "$vmaf_summary" | sed -n 's/.*mean=\([^ ]*\).*/\1/p')

    if [ -n "$vmaf_mean" ]; then
        echo "VMAF mean score: ${vmaf_mean} (report: $vmaf_csv)"
        if [ "$interactive_review" = true ]; then
            echo "$vmaf_mean 85" | awk '{
                if ($1 >= 93) print "Quality: excellent — little visible loss expected.";
                else if ($1 >= 85) print "Quality: good — minor loss; bitrate may be adequate.";
                else if ($1 >= 75) print "Quality: fair — visible loss possible; consider a higher -b bitrate.";
                else print "Quality: low — strong loss likely; raise -b or adjust resolution scaling.";
            }'
            if echo "$vmaf_mean 85" | awk '{ exit !($1 < $2) }'; then
                echo ""
                read -p "VMAF is below 85. Re-open settings menu before your next encode? [y/N]: " vmaf_reconfig
                case "$vmaf_reconfig" in
                    y|Y|yes|Yes)
                        run_configuration_menu
                        ;;
                esac
            fi
        fi
    else
        echo "VMAF report saved: $vmaf_csv"
    fi
    return 0
}

should_run_vmaf_check() {
    if [ "$split_duration_enabled" = true ]; then
        return 1
    fi
    if should_copy_video_stream; then
        return 1
    fi
    if [ "$vmaf_check" = true ] || [ "$interactive_review" = true ]; then
        return 0
    fi
    return 1
}

run_file_analysis() {
    echo "\nAnalyzing input files..."
    total_size=0

    for file in "$@"; do
        check_file "$file"
        get_file_info "$file"

        if [ -z "$audio_track" ]; then
            audio_track=$(get_english_audio_track)
            if [ ! -z "$audio_track" ]; then
                fetch_file_metadata "$file"
            fi
        fi
        apply_audio_channel_defaults
        echo "Audio (if transcoded): $(describe_audio_layout)"

        duration=${file_duration%.*}
        if [ -z "$duration" ]; then
            echo "Error: Failed to get duration for '$file'"
            exit 1
        fi

        compute_encode_options
        estimated_bytes=$(print_output_size_estimate "$file" total_only)
        total_size=$(echo "$total_size + $estimated_bytes" | bc)

        echo "$(basename "$file"): ~$(format_size $estimated_bytes) projected (video + selected audio/subs)"
    done

    echo "\nCombined projected total: $(format_size $total_size)"
    echo "(Per-track breakdown appears in Execution Plan)"
    check_codec_compatibility "$1"
}

# Interactive analysis, optional review gate (-i), and configuration menu
if [ "$silent_mode" = false ]; then
    run_file_analysis "$@"
    input_files=("$@")

    first_file="$1"
    fetch_file_metadata "$first_file"
    if [ -z "$audio_track" ]; then
        audio_track=$(get_english_audio_track)
        if [ ! -z "$audio_track" ]; then
            fetch_file_metadata "$first_file"
        fi
    fi
    apply_audio_channel_defaults

    if [ "$interactive_review" = true ]; then
        while true; do
            show_execution_plan "$first_file"
            echo ""
            echo "1) Proceed with encoding"
            echo "2) Configure settings (bitrate, tracks, resolution, etc.)"
            read -p "Enter choice [1-2]: " review_choice
            case "$review_choice" in
                1)
                    break
                    ;;
                2)
                    run_configuration_menu
                    fetch_file_metadata "$first_file"
                    apply_audio_channel_defaults
                    break
                    ;;
                *)
                    echo "Invalid choice. Please enter 1 or 2."
                    ;;
            esac
        done
    else
        show_execution_plan "$first_file"
        run_configuration_menu
    fi
fi

# Process the files
for file in "$@"; do
    # Check if file exists and is readable
    check_file "$file"
    
    # Fetch all metadata for this file (if not already fetched in silent mode)
    fetch_file_metadata "$file"
    if [ -z "$audio_track" ]; then
        audio_track=$(get_english_audio_track)
        if [ ! -z "$audio_track" ]; then
            fetch_file_metadata "$file"
        fi
    fi
    apply_audio_channel_defaults

    echo "Processing: $file"
    
    # Determine output location and handle splitting
    if [ "$split_duration_enabled" = true ]; then
        # Parse filename stem (add -reencoded when output extension matches input)
        base_name=$(get_output_stem_for_file "$file")
        
        # Determine base directory for split output
        split_base_dir=""
        if [ -n "$output_dir" ]; then
            split_base_dir="$output_dir"
        else
            split_base_dir="$(dirname "${file}")"
        fi
        
        # Use the create_output_directory function with timestamp enabled
        split_output_dir=$(create_output_directory "$split_base_dir" "$base_name" "true" "true")
        
        # Convert split duration to frames if needed
        if [ "$split_duration_unit" = "frames" ]; then
            split_frames="$split_duration_value"
        else
            split_frames=$(seconds_to_frames "$split_duration_value")
        fi
        
        # Get total duration in frames
        fps=$(get_video_frame_rate)
        if [ -z "$fps" ] || [ "$fps" = "0" ]; then
            fps=30
        fi
        total_duration=$(echo "$file_duration" | awk '{printf "%.2f", $1}')
        total_frames=$(echo "$total_duration $fps" | awk '{printf "%.0f", $1 * $2}')
        
        # Calculate number of segments needed
        num_segments=$(echo "$total_frames $split_frames" | awk '{printf "%.0f", ($1 / $2) + 0.5}')
        if [ "$num_segments" -lt 1 ]; then
            num_segments=1
        fi
        
        echo "  Will be split into $num_segments segments"
    else
        output_file=$(get_output_path_for_file "$file")
    fi

    compute_encode_options
    
    # Encode file(s) - either split or single
    if [ "$split_duration_enabled" = true ]; then
        # Encode each segment
        segment_num=1
        current_frame=0
        
        while [ "$segment_num" -le "$num_segments" ]; do
            # Format segment number with 3 digits
            segment_num_str=$(printf "%03d" "$segment_num")
            segment_output_file="$split_output_dir/${base_name}_${segment_num_str}.${output_ext}"
            
            # Calculate start time in seconds
            start_seconds=$(echo "$current_frame $fps" | awk '{printf "%.2f", $1 / $2}')
            
            # Calculate duration for this segment
            remaining_frames=$((total_frames - current_frame))
            if [ "$remaining_frames" -gt "$split_frames" ]; then
                segment_duration_frames="$split_frames"
            else
                segment_duration_frames="$remaining_frames"
            fi
            segment_duration_seconds=$(echo "$segment_duration_frames $fps" | awk '{printf "%.2f", $1 / $2}')
            
            echo "  Encoding segment $segment_num/$num_segments: ${base_name}_${segment_num_str}.${output_ext}"
            
            # Build ffmpeg command with -ss and -t for segment extraction
            if [ "$keep_chapters" = true ]; then
                preview_ffmpeg_command "$file" "$segment_output_file"
                ffmpeg -ss "$start_seconds" -i "$file" -t "$segment_duration_seconds" -map 0:v:0 $audio_map $subtitle_map $video_codec_opt \
                    $video_filter $audio_codec_opt $subtitle_codec_opt ${ffmpeg_args:+$ffmpeg_args }"$segment_output_file" || {
                        echo "Error: FFmpeg encoding failed for segment $segment_num of '$file'"
                        exit 1
                    }
            else
                preview_ffmpeg_command "$file" "$segment_output_file"
                ffmpeg -ss "$start_seconds" -i "$file" -t "$segment_duration_seconds" -map 0:v:0 $audio_map $subtitle_map -map_chapters -1 -map_metadata -1 $video_codec_opt \
                    $video_filter $audio_codec_opt $subtitle_codec_opt ${ffmpeg_args:+$ffmpeg_args }"$segment_output_file" || {
                        echo "Error: FFmpeg encoding failed for segment $segment_num of '$file'"
                        exit 1
                    }
            fi
            
            # Move to next segment
            current_frame=$((current_frame + segment_duration_frames))
            segment_num=$((segment_num + 1))
        done
        
        echo "Completed: $file -> $split_output_dir/ (${num_segments} segments)"
    else
        # Normal single file encoding
        if [ "$keep_chapters" = true ]; then
            preview_ffmpeg_command "$file" "$output_file"
            ffmpeg -i "$file" -map 0:v:0 $audio_map $subtitle_map $video_codec_opt \
                $video_filter $audio_codec_opt $subtitle_codec_opt ${ffmpeg_args:+$ffmpeg_args }"$output_file" || {
                    echo "Error: FFmpeg encoding failed for '$file'"
                    exit 1
                }
        else
            preview_ffmpeg_command "$file" "$output_file"
            ffmpeg -i "$file" -map 0:v:0 $audio_map $subtitle_map -map_chapters -1 -map_metadata -1 $video_codec_opt \
                $video_filter $audio_codec_opt $subtitle_codec_opt ${ffmpeg_args:+$ffmpeg_args }"$output_file" || {
                    echo "Error: FFmpeg encoding failed for '$file'"
                    exit 1
                }
        fi
        echo "Completed: $file -> $output_file"
        if should_run_vmaf_check; then
            run_vmaf_post_encode_check "$file" "$output_file"
        fi
    fi
done