#!/bin/sh

# Compare two video files with VMAF at sampled moments (stills or short segments).
# Reference = original/source; distorted = encoded/output.

print_usage() {
    echo "Usage: $0 [options] <reference> <distorted> [output.csv] [num_moments]"
    echo ""
    echo "Compare reference (source) to distorted (encoded) video using VMAF."
    echo "Default mode extracts still frames at evenly spaced timestamps."
    echo "If output.csv is omitted, writes next to the distorted file as <name>_vmaf.csv"
    echo "If only a number is given as the 3rd argument, it is treated as num_moments."
    echo ""
    echo "Options:"
    echo "  -k              Keep temp stills/segments (opens folder in Finder on macOS)"
    echo "  -s              Stills mode (default): one frame per moment"
    echo "  -S seconds      Segments mode: compare short clips of N seconds"
    echo "  -t directory    Use this temp directory (created if missing)"
    echo "  -q              Quiet: minimal terminal output"
    echo "  -F              Accurate seek (-ss after -i); default is fast sparse windows (-ss before -i)"
    echo ""
    echo "Stills are full-resolution lossless PNG. Default uses fast keyframe seek; -F for frame-accurate seek."
    echo ""
    echo "Requires ffmpeg and ffprobe on your PATH, built with the libvmaf filter (Homebrew's is),"
    echo "plus python3. Set VMAF_MODEL=/path/to/vmaf_v0.6.1.json to use a specific model file."
    echo "Scores: about 93+ excellent, 85+ good, 75+ fair, lower means strong visible loss."
    echo ""
    echo "Examples:"
    echo "  $0 source.mkv encoded.mp4 vmaf_report.csv 10"
    echo "  $0 -k -s source.mkv encoded.mp4 5"
    echo "  $0 -k -s source.mkv encoded.mp4 vmaf_report.csv 5"
    echo "  $0 -S 2 source.mkv encoded.mp4 vmaf_report.csv 5"
    exit 1
}

keep_temp=false
stills_mode=true
segment_seconds=""
temp_dir=""
quiet=false
force_seek=false
num_moments=5

while [ $# -gt 0 ]; do
    case "$1" in
        -k) keep_temp=true; shift ;;
        -s) stills_mode=true; shift ;;
        -S)
            if [ $# -lt 2 ]; then
                echo "Error: -S requires a duration in seconds"
                print_usage
            fi
            stills_mode=false
            segment_seconds="$2"
            shift 2
            ;;
        -t)
            if [ $# -lt 2 ]; then
                echo "Error: -t requires a directory path"
                print_usage
            fi
            temp_dir="$2"
            shift 2
            ;;
        -q) quiet=true; shift ;;
        -F) force_seek=true; shift ;;
        -h|--help) print_usage ;;
        -*) echo "Error: Unknown option: $1"; print_usage ;;
        *)
            break
            ;;
    esac
done

if [ $# -lt 2 ]; then
    print_usage
fi

reference="$1"
distorted="$2"
shift 2
output_csv=""
case $# in
    0)
        ;;
    1)
        if echo "$1" | grep -qE '^[0-9]+$'; then
            num_moments="$1"
        else
            output_csv="$1"
        fi
        ;;
    *)
        output_csv="$1"
        num_moments="$2"
        ;;
esac

dist_dir=$(dirname "$distorted")
dist_base=$(basename "$distorted")
dist_stem=${dist_base%.*}
[ -z "$dist_stem" ] && dist_stem="$dist_base"
if [ -z "$output_csv" ]; then
    output_csv="${dist_dir}/${dist_stem}_vmaf.csv"
fi
case "$output_csv" in
    *.csv) ;;
    *) output_csv="${output_csv}.csv" ;;
esac

if [ ! -f "$reference" ]; then
    echo "Error: Reference file not found: $reference"
    exit 1
fi
if [ ! -f "$distorted" ]; then
    echo "Error: Distorted file not found: $distorted"
    exit 1
fi
if ! echo "$num_moments" | grep -qE '^[0-9]+$' || [ "$num_moments" -lt 1 ]; then
    echo "Error: num_moments must be a positive integer"
    exit 1
fi

# Startup checks: required tools, and an ffmpeg build that has the libvmaf filter.
check_requirements() {
    local missing=""
    local tool
    for tool in ffmpeg ffprobe python3 awk; do
        if ! command -v "$tool" >/dev/null 2>&1; then
            missing="$missing $tool"
        fi
    done
    if [ -n "$missing" ]; then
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
                    echo "  - python3 (reads VMAF scores and file details): brew install python, or xcode-select --install" >&2
                    ;;
                awk)
                    echo "  - awk (calculations): normally included with macOS and Linux" >&2
                    ;;
            esac
        done
        echo "" >&2
        echo "Install what is missing, open a NEW terminal, and run this script again." >&2
        exit 1
    fi

    if ! ffmpeg -hide_banner -filters 2>/dev/null | awk '$2 == "libvmaf" { found = 1 } END { exit !found }'; then
        echo "Error: this ffmpeg build ($(command -v ffmpeg)) does not include the libvmaf filter," >&2
        echo "       which is what measures VMAF. Homebrew's ffmpeg includes it:  brew install ffmpeg" >&2
        echo "       To check any build:  ffmpeg -filters | grep libvmaf" >&2
        exit 1
    fi
}

check_requirements

# Optional: set VMAF_MODEL=/path/to/vmaf_v0.6.1.json to use a specific model file.
# Otherwise the usual install locations are tried, and libvmaf's built-in default model is used if none is found.
find_vmaf_model() {
    if [ -n "$VMAF_MODEL" ] && [ -f "$VMAF_MODEL" ]; then
        echo "$VMAF_MODEL"
        return 0
    fi
    for candidate in \
        "/opt/homebrew/share/libvmaf/model/vmaf_v0.6.1.json" \
        "/usr/local/share/libvmaf/model/vmaf_v0.6.1.json" \
        "/opt/homebrew/share/model/vmaf_v0.6.1.json" \
        "/usr/local/share/model/vmaf_v0.6.1.json" \
        "/usr/share/model/vmaf_v0.6.1.json"; do
        if [ -f "$candidate" ]; then
            echo "$candidate"
            return 0
        fi
    done
    return 1
}

duration_is_valid() {
    echo "$1" | awk 'END { exit !(NF && $1 > 0) }'
}

get_duration() {
    local file="$1"
    local stream_dur format_dur
    stream_dur=$(ffprobe -v error -select_streams v:0 -show_entries stream=duration \
        -of default=noprint_wrappers=1:nokey=1 "$file" 2>/dev/null | head -1)
    format_dur=$(ffprobe -v error -show_entries format=duration \
        -of default=noprint_wrappers=1:nokey=1 "$file" 2>/dev/null | head -1)
    if [ -n "$stream_dur" ] && echo "$stream_dur" | grep -qE '^[0-9.]+$' && duration_is_valid "$stream_dur"; then
        echo "$stream_dur"
        return 0
    fi
    if [ -n "$format_dur" ] && echo "$format_dur" | grep -qE '^[0-9.]+$' && duration_is_valid "$format_dur"; then
        echo "$format_dur"
        return 0
    fi
    return 1
}

# Return "mean stddev" luma stats from a small grayscale thumbnail (not 1x1 — that hits letterboxing).
frame_luma_stats() {
    ffmpeg -hide_banner -v error -i "$1" \
        -vf "scale=320:180:force_original_aspect_ratio=decrease,format=gray" \
        -frames:v 1 -f rawvideo - 2>/dev/null | od -An -tu1 | awk '
{
    for (i = 1; i <= NF; i++) {
        v = $i
        s += v
        ss += v * v
        n++
    }
}
END {
    if (n == 0) exit 1
    m = s / n
    var = ss / n - m * m
    if (var < 0) var = 0
    printf "%.2f %.2f", m, sqrt(var)
}'
}

log_progress() {
    [ "$quiet" = true ] && return 0
    printf '%s  %s\n' "$(date '+%H:%M:%S')" "$*" >&2
}

# Small CSV in the stills folder: which file is ref vs dist, codecs, bitrates.
write_compare_sources_csv() {
    local out_csv="$1"
    python3 - "$out_csv" "$reference" "$distorted" <<'PY'
import csv
import json
import subprocess
import sys

out_path, ref_path, dist_path = sys.argv[1:4]

def probe(path):
    cmd = [
        "ffprobe", "-v", "error", "-select_streams", "v:0",
        "-show_entries", "stream=codec_name,profile,width,height,bit_rate",
        "-show_entries", "stream_tags=BPS",
        "-show_entries", "format=duration,bit_rate,size",
        "-of", "json",
        path,
    ]
    try:
        raw = subprocess.check_output(cmd, stderr=subprocess.DEVNULL, text=True)
        data = json.loads(raw)
    except (subprocess.CalledProcessError, json.JSONDecodeError):
        return {}
    stream = {}
    if data.get("streams"):
        stream = data["streams"][0]
    fmt = data.get("format") or {}
    tags = stream.get("tags") or {}
    bit_rate = stream.get("bit_rate") or tags.get("BPS") or fmt.get("bit_rate")
    bitrate_source = "N/A"
    if stream.get("bit_rate"):
        bitrate_source = "video_stream"
    elif tags.get("BPS"):
        bitrate_source = "stream_tag_BPS"
    elif fmt.get("bit_rate"):
        bitrate_source = "container"
    if not bit_rate:
        try:
            size_b = int(fmt.get("size", 0))
            dur = float(fmt.get("duration", 0))
            if size_b > 0 and dur > 0:
                bit_rate = str(int(size_b * 8 / dur))
                bitrate_source = "estimated_from_file_size"
        except (TypeError, ValueError):
            pass
    return {
        "codec": stream.get("codec_name", "N/A"),
        "profile": stream.get("profile", "N/A"),
        "width": stream.get("width", "N/A"),
        "height": stream.get("height", "N/A"),
        "bitrate_bps": bit_rate if bit_rate else "N/A",
        "bitrate_source": bitrate_source,
        "duration_sec": fmt.get("duration", "N/A"),
    }

def fmt_bitrate(bps):
    if bps in (None, "", "N/A"):
        return "N/A"
    try:
        bps = int(bps)
    except (TypeError, ValueError):
        return str(bps)
    if bps >= 1_000_000:
        return f"{bps / 1_000_000:.3f} Mbps ({bps} bps)"
    if bps >= 1_000:
        return f"{bps / 1_000:.1f} kbps ({bps} bps)"
    return f"{bps} bps"

rows = []
for role, path in (("reference", ref_path), ("distorted", dist_path)):
    info = probe(path)
    rows.append({
        "role": role,
        "file_path": path,
        "file_name": path.rsplit("/", 1)[-1],
        "video_codec": info.get("codec", "N/A"),
        "video_profile": info.get("profile", "N/A"),
        "resolution": (
            f"{info.get('width')}x{info.get('height')}"
            if info.get("width") not in (None, "N/A") and info.get("height") not in (None, "N/A")
            else "N/A"
        ),
        "video_bitrate": fmt_bitrate(info.get("bitrate_bps")),
        "video_bitrate_bps": info.get("bitrate_bps", "N/A"),
        "bitrate_source": info.get("bitrate_source", "N/A"),
        "duration_sec": info.get("duration_sec", "N/A"),
    })

fieldnames = [
    "role", "file_path", "file_name", "video_codec", "video_profile",
    "resolution", "video_bitrate", "video_bitrate_bps", "bitrate_source", "duration_sec",
]
with open(out_path, "w", newline="") as f:
    writer = csv.DictWriter(f, fieldnames=fieldnames)
    writer.writeheader()
    writer.writerows(rows)
PY
}

open_in_finder() {
    local dir="$1"
    [ -d "$dir" ] || return 0
    if [ "$(uname)" = Darwin ] && command -v open >/dev/null 2>&1; then
        open "$dir"
    fi
}

# Skip only truly flat frames: very low contrast AND very dark or bright.
is_flat_stats() {
    echo "$1" | awk '{
        if (NF < 2) exit 1
        if ($2 < 12 && $1 < 15) exit 0
        if ($2 < 12 && $1 > 240) exit 0
        exit 1
    }'
}

is_flat_image() {
    local stats
    stats=$(frame_luma_stats "$1") || return 1
    is_flat_stats "$stats"
}

# Full-resolution lossless PNG (no scale, no lossy codec).
# accurate_seek=true: -i then -ss (slow, frame-accurate). false: -ss before -i (fast keyframe seek).
extract_still() {
    local input="$1"
    local timestamp="$2"
    local output="$3"
    local accurate_seek="${4:-false}"

    if [ "$accurate_seek" = true ]; then
        log_progress "    accurate seek $(basename "$input") @ ${timestamp}s ..."
        ffmpeg -nostdin -hide_banner -v error -i "$input" -ss "$timestamp" \
            -map 0:v:0 -an -sn -dn \
            -frames:v 1 -update 1 -c:v png -pred 0 -compression_level 1 "$output" 2>/dev/null
    else
        log_progress "    fast seek $(basename "$input") @ ${timestamp}s ..."
        ffmpeg -nostdin -hide_banner -v error -ss "$timestamp" -i "$input" \
            -map 0:v:0 -an -sn -dn \
            -frames:v 1 -update 1 -c:v png -pred 0 -compression_level 1 "$output" 2>/dev/null
    fi
}

# Extract stills at planned timestamps. Fast seek: -ss before -i (keyframe-nearest).
# Accurate seek (-F): -ss after -i (exact frame). Do not use select=gte(t,TARGET) with
# input seeking — timestamps reset to ~0 after -ss before -i, which grabs early frames.
extract_stills_sparse_windows() {
    local input="$1"
    local prefix="$2"
    local idx=1
    local ts

    for ts in $planned_timestamps; do
        [ -n "$ts" ] || continue
        log_progress "  extract $(basename "$input") moment ${idx}/${num_moments} @ ${ts}s..."
        extract_still "$input" "$ts" "${temp_dir}/${prefix}$(printf '%03d' "$idx").png" "$force_seek" || return 1
        idx=$((idx + 1))
    done
}

extract_segment() {
    local input="$1"
    local timestamp="$2"
    local duration="$3"
    local output="$4"
    ffmpeg -hide_banner -v error -ss "$timestamp" -i "$input" -t "$duration" \
        -c:v libx264 -preset ultrafast -crf 18 -an "$output" 2>/dev/null
}

# Escape a path for use inside an ffmpeg filter option value.
ffmpeg_filter_escape() {
    printf '%s' "$1" | sed 's/\\/\\\\/g; s/:/\\:/g; s/'\''/\\'\''/g; s/ /\\ /g'
}

# Run VMAF between two inputs (PNG stills or short MP4 segments). Prints score to stdout.
run_vmaf_pair() {
    local distorted_input="$1"
    local reference_input="$2"
    local log_json="$3"
    local model_path="$4"
    local log_json_safe model_path_safe vmaf_opts

    # libvmaf log_path breaks on spaces/apostrophes in filter strings; use /tmp.
    if echo "$log_json" | grep -q '[ '"'"']'; then
        log_json_safe=$(mktemp "${TMPDIR:-/tmp}/vmaf_log.XXXXXX.json")
    else
        log_json_safe="$log_json"
    fi

    vmaf_opts="log_fmt=json:log_path=$(ffmpeg_filter_escape "$log_json_safe")"
    if [ -n "$model_path" ]; then
        model_path_safe=$(ffmpeg_filter_escape "$model_path")
        vmaf_opts="model=path=${model_path_safe}:${vmaf_opts}"
    fi

    rm -f "$log_json_safe"
    log_progress "    running VMAF on $(basename "$distorted_input") vs $(basename "$reference_input") ..."
    if [ "$stills_mode" = true ]; then
        ffmpeg -nostdin -hide_banner -v error -loop 1 -framerate 1 -i "$distorted_input" -loop 1 -framerate 1 -i "$reference_input" \
            -lavfi "[0:v][1:v]scale2ref[dist][ref];[dist][ref]libvmaf=${vmaf_opts}:n_subsample=1" \
            -frames:v 1 -f null - 2>/dev/null
    else
        ffmpeg -nostdin -hide_banner -v error -i "$distorted_input" -i "$reference_input" \
            -lavfi "[0:v][1:v]scale2ref[dist][ref];[dist][ref]libvmaf=${vmaf_opts}" \
            -f null - 2>/dev/null
    fi

    if [ ! -f "$log_json_safe" ]; then
        return 1
    fi
    python3 - "$log_json_safe" <<'PY'
import json, sys
path = sys.argv[1]
with open(path) as f:
    data = json.load(f)
score = None
if "pooled_metrics" in data and "vmaf" in data["pooled_metrics"]:
    score = data["pooled_metrics"]["vmaf"].get("mean")
elif "frames" in data and data["frames"]:
    vals = [fr["metrics"]["vmaf"] for fr in data["frames"] if "metrics" in fr and "vmaf" in fr["metrics"]]
    if vals:
        score = sum(vals) / len(vals)
if score is None:
    sys.exit(1)
print(f"{score:.4f}")
PY
}

ref_duration=$(get_duration "$reference")
dist_duration=$(get_duration "$distorted")
if [ -z "$ref_duration" ] || [ -z "$dist_duration" ]; then
    echo "Error: Could not read duration from input files"
    exit 1
fi

compare_duration=$(echo "$ref_duration $dist_duration" | awk '{ if ($1 < $2) print $1; else print $2 }')
margin=$(echo "$compare_duration" | awk '{ printf "%.3f", $1 * 0.05 }')
usable_start=$(echo "$compare_duration $margin" | awk '{ printf "%.3f", $2 }')
usable_end=$(echo "$compare_duration $margin" | awk '{ printf "%.3f", $1 - $2 }')
if echo "$usable_end $usable_start" | awk '{ exit !($1 > $2) }'; then
    usable_start="0"
    usable_end="$compare_duration"
fi

vmaf_model=$(find_vmaf_model) || vmaf_model=""

output_csv_dir=$(dirname "$output_csv")
output_csv_name=$(basename "$output_csv")
if [ -z "$output_csv_dir" ] || [ "$output_csv_dir" = "." ]; then
    output_csv_dir=$(pwd)
    output_csv="${output_csv_dir}/${output_csv_name}"
fi
mkdir -p "$output_csv_dir" || {
    echo "Error: Could not create output directory: $output_csv_dir"
    exit 1
}

if [ -z "$temp_dir" ]; then
    temp_stamp=$(date +%Y%m%d_%H%M%S)
    temp_dir="${output_csv_dir}/vmaf_compare_${temp_stamp}"
    temp_created=true
else
    temp_created=false
fi
mkdir -p "$temp_dir" || {
    echo "Error: Could not create temp directory: $temp_dir"
    exit 1
}

compare_sources_csv="${temp_dir}/compare_sources.csv"
write_compare_sources_csv "$compare_sources_csv" || {
    echo "Warning: Could not write source file metadata to $compare_sources_csv"
}
sources_csv_copy="${output_csv_dir}/${dist_stem}_vmaf_sources.csv"
cp "$compare_sources_csv" "$sources_csv_copy" 2>/dev/null || true

if [ "$quiet" = false ]; then
    echo "VMAF compare: $(basename "$reference") vs $(basename "$distorted")"
    echo "  Moments: $num_moments  Mode: $([ "$stills_mode" = true ] && echo stills || echo "${segment_seconds}s segments")"
    echo "  Temp: $temp_dir"
    echo "  Sources: $compare_sources_csv"
    if [ "$stills_mode" = true ]; then
        if [ "$force_seek" = true ]; then
            echo "  Stills: frame-accurate seek (-F); slower, exact timestamp."
        else
            echo "  Stills: fast keyframe seek (default); lands on nearest keyframe before target time."
        fi
    fi
fi

# Precompute and show planned sample times
planned_timestamps=""
moment_slot=0
while [ "$moment_slot" -lt "$num_moments" ]; do
    ts=$(echo "$usable_start $usable_end $num_moments $moment_slot" | awk '
{
    start = $1; end = $2; n = $3; i = $4;
    if (n <= 1) { printf "%.3f", (start + end) / 2; exit }
    printf "%.3f", start + (end - start) * (i + 0.5) / n
}')
    planned_timestamps="${planned_timestamps} ${ts}"
    if [ "$num_moments" -eq 1 ]; then
        log_progress "Planned moment 1/1: ${ts}s (midpoint of film, between 5% and 95% marks)"
    else
        log_progress "Planned moment $((moment_slot + 1))/${num_moments}: ${ts}s"
    fi
    moment_slot=$((moment_slot + 1))
done

printf 'moment_index,timestamp_sec,vmaf_score,status,reference_asset,distorted_asset\n' > "$output_csv"

stills_preextracted=false
if [ "$stills_mode" = true ]; then
    log_progress "Extracting stills (${num_moments} per file)..."
    extract_stills_sparse_windows "$distorted" "dist_" || {
        echo "Error: Failed to extract stills from encoded file"
        exit 1
    }
    extract_stills_sparse_windows "$reference" "ref_" || {
        echo "Error: Failed to extract stills from reference file"
        exit 1
    }
    stills_preextracted=true
    log_progress "Stills extracted; running VMAF on each moment..."
fi

moment_index=0
compared=0
skipped_flat=0
skipped_error=0
vmaf_sum=0
vmaf_min=""
vmaf_max=""
moment_slot=0

while [ "$compared" -lt "$num_moments" ] && [ "$moment_slot" -lt "$num_moments" ]; do
    moment_index=$((moment_index + 1))
    base_timestamp=$(echo "$usable_start $usable_end $num_moments $moment_slot" | awk '
{
    start = $1; end = $2; n = $3; i = $4;
    if (n <= 1) { printf "%.3f", (start + end) / 2; exit }
    printf "%.3f", start + (end - start) * (i + 0.5) / n
}')

    moment_ok=false
    retry=0
    while [ "$retry" -lt 3 ] && [ "$moment_ok" = false ]; do
        timestamp=$(echo "$base_timestamp $retry" | awk '{ printf "%.3f", $1 + ($2 * 30) }')
        ref_asset="$temp_dir/ref_$(printf '%03d' "$moment_index").png"
        dist_asset="$temp_dir/dist_$(printf '%03d' "$moment_index").png"

    if [ "$stills_mode" = true ]; then
        log_progress "Moment ${moment_index}/${num_moments} @ ${timestamp}s (attempt $((retry + 1))/3)"
        if [ "$stills_preextracted" = true ] && [ "$retry" -eq 0 ] \
            && [ -f "$dist_asset" ] && [ -f "$ref_asset" ]; then
            :
        else
            extract_still "$distorted" "$timestamp" "$dist_asset" "$force_seek" || {
                log_progress "    encoded extract failed, retrying..."
                retry=$((retry + 1))
                continue
            }
            extract_still "$reference" "$timestamp" "$ref_asset" "$force_seek" || {
                log_progress "    reference extract failed, retrying..."
                retry=$((retry + 1))
                continue
            }
        fi
        log_progress "    checking brightness..."
        ref_stats=$(frame_luma_stats "$ref_asset" 2>/dev/null) || ref_stats=""
        dist_stats=$(frame_luma_stats "$dist_asset" 2>/dev/null) || dist_stats=""
        if is_flat_stats "$ref_stats" || is_flat_stats "$dist_stats"; then
            if [ "$quiet" = false ]; then
                echo "  Moment $moment_index @ ${timestamp}s: skipped (flat frame, luma ref=${ref_stats:-?} dist=${dist_stats:-?})"
            fi
            retry=$((retry + 1))
            continue
        fi
        vmaf_log="$temp_dir/vmaf_$(printf '%03d' "$moment_index").json"
        if [ ! -s "$dist_asset" ] || [ ! -s "$ref_asset" ]; then
            log_progress "    missing or empty still(s), retrying..."
            retry=$((retry + 1))
            continue
        fi
        score=$(run_vmaf_pair "$dist_asset" "$ref_asset" "$vmaf_log" "$vmaf_model") || {
            log_progress "    VMAF failed (still bytes: $(wc -c < "$dist_asset" 2>/dev/null || echo 0)/$(wc -c < "$ref_asset" 2>/dev/null || echo 0)), retrying..."
            retry=$((retry + 1))
            continue
        }
        log_progress "    moment ${moment_index} VMAF score: ${score}"
    else
        ref_asset="$temp_dir/ref_$(printf '%03d' "$moment_index").mp4"
        dist_asset="$temp_dir/dist_$(printf '%03d' "$moment_index").mp4"
        extract_segment "$reference" "$timestamp" "$segment_seconds" "$ref_asset" || {
            printf '%s,%s,,"extract_failed","%s","%s"\n' "$moment_index" "$timestamp" "$ref_asset" "$dist_asset" >> "$output_csv"
            skipped_error=$((skipped_error + 1))
            continue
        }
        extract_segment "$distorted" "$timestamp" "$segment_seconds" "$dist_asset" || {
            printf '%s,%s,,"extract_failed","%s","%s"\n' "$moment_index" "$timestamp" "$ref_asset" "$dist_asset" >> "$output_csv"
            skipped_error=$((skipped_error + 1))
            continue
        }
        ref_still="$temp_dir/ref_check_$(printf '%03d' "$moment_index").png"
        dist_still="$temp_dir/dist_check_$(printf '%03d' "$moment_index").png"
        extract_still "$ref_asset" "0" "$ref_still"
        extract_still "$dist_asset" "0" "$dist_still"
        if is_flat_image "$ref_still" || is_flat_image "$dist_still"; then
            if [ "$quiet" = false ]; then
                echo "  Moment $moment_index @ ${timestamp}s: skipped (flat segment preview)"
            fi
            retry=$((retry + 1))
            continue
        fi
        vmaf_log="$temp_dir/vmaf_$(printf '%03d' "$moment_index").json"
        score=$(run_vmaf_pair "$dist_asset" "$ref_asset" "$vmaf_log" "$vmaf_model") || {
            retry=$((retry + 1))
            continue
        }
    fi

        moment_ok=true
    done

    if [ "$moment_ok" = false ]; then
        printf '%s,%s,,"skipped_flat","%s","%s"\n' "$moment_index" "$base_timestamp" \
            "$temp_dir/ref_$(printf '%03d' "$moment_index").png" \
            "$temp_dir/dist_$(printf '%03d' "$moment_index").png" >> "$output_csv"
        skipped_flat=$((skipped_flat + 1))
    else
        compared=$((compared + 1))
        vmaf_sum=$(echo "$vmaf_sum $score" | awk '{ printf "%.4f", $1 + $2 }')
        if [ -z "$vmaf_min" ] || echo "$score $vmaf_min" | awk '{ exit !($1 < $2) }'; then
            vmaf_min="$score"
        fi
        if [ -z "$vmaf_max" ] || echo "$score $vmaf_max" | awk '{ exit !($1 > $2) }'; then
            vmaf_max="$score"
        fi
        printf '%s,%s,%s,"ok","%s","%s"\n' "$moment_index" "$timestamp" "$score" "$ref_asset" "$dist_asset" >> "$output_csv"
        if [ "$quiet" = false ]; then
            echo "  Moment $moment_index @ ${timestamp}s: VMAF ${score} (luma ref=${ref_stats} dist=${dist_stats})"
        fi
        log_progress "Moment ${moment_index}/${num_moments} done."
    fi
    moment_slot=$((moment_slot + 1))
done

if [ "$compared" -eq 0 ]; then
    echo "Error: No valid moments could be compared (flat frames or errors)"
    echo "  CSV: $output_csv"
    echo "  Sources: $sources_csv_copy"
    if [ "$keep_temp" = true ]; then
        echo "  Temp kept: $temp_dir (includes compare_sources.csv)"
        open_in_finder "$temp_dir"
    elif [ "$temp_created" = true ]; then
        rm -rf "$temp_dir"
    fi
    exit 1
fi

vmaf_mean=$(echo "$vmaf_sum $compared" | awk '{ printf "%.4f", $1 / $2 }')

if [ "$quiet" = false ]; then
    echo ""
    echo "VMAF summary: mean=${vmaf_mean} min=${vmaf_min} max=${vmaf_max}"
    echo "  Compared: ${compared}  Skipped (flat): ${skipped_flat}  Errors: ${skipped_error}"
    echo "  CSV: $output_csv"
    echo "  Sources: $compare_sources_csv"
    echo "  Sources copy: $sources_csv_copy"
    if [ "$keep_temp" = true ]; then
        echo "  Temp kept: $temp_dir"
    fi
fi

# Machine-readable summary for callers (e.g. hevc_encode script)
echo "VMAF_SUMMARY mean=${vmaf_mean} min=${vmaf_min} max=${vmaf_max} compared=${compared} skipped_flat=${skipped_flat} errors=${skipped_error}"

if [ "$keep_temp" = true ]; then
    open_in_finder "$temp_dir"
elif [ "$temp_created" = true ]; then
    rm -rf "$temp_dir"
fi
# compare_sources.csv copy remains at $sources_csv_copy when temp is removed
