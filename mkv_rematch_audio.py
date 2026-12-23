#!/usr/bin/env python3
"""Detect and fix MKV files whose audio tracks were swapped between episodes.

By default, the script catalogs each MKV's video fades to black and its audio
act-break silences, then finds the pairing of videos and audio sets whose break
timings line up best (falling back to stream duration when a file has fewer than
two fades). It displays the catalog and proposed rematching, and—after
confirmation—remuxes new "<video stem>--corrected.mkv" files without modifying
any originals.

Run with -h (or with no arguments) for the full, detailed explanation.

Written using Cursor.
"""

from __future__ import annotations

import sys

MIN_PYTHON = (3, 9)
if sys.version_info < MIN_PYTHON:
    sys.stderr.write(
        "ERROR: this script needs Python %d.%d or newer (found %d.%d.%d).\n"
        "       Install a newer Python from https://www.python.org/downloads/ "
        "(or: brew install python), then run it again.\n"
        % (MIN_PYTHON + tuple(sys.version_info[:3]))
    )
    raise SystemExit(1)

import argparse
import array
import concurrent.futures
import json
import math
import os
import re
import shutil
import statistics
import subprocess
import tempfile
from dataclasses import dataclass, field
from pathlib import Path

SUFFIX = "--corrected"
CACHE_VERSION = 1
LEAD_IN_SEC = 15.0       # ignore opening black/silence before 15s when matching
AUDIO_RATE = 1000        # Hz for fast mono envelope extraction
BIN_SEC = 0.10           # seconds per RMS bin (100 samples at 1000 Hz)
MAX_SILENCE_SPAN = 4.0   # cap trailing padding when comparing intervals

Interval = tuple[float, float]
BLACK_RE = re.compile(r"black_start:([0-9.]+)\s+black_end:([0-9.]+)")


@dataclass
class MediaInfo:
    path: Path
    video_duration: float | None = None
    audio_durations: list[float] = field(default_factory=list)
    has_subtitles: bool = False
    video_label: str = ""
    audio_tracks: list[tuple[str, float | None]] = field(default_factory=list)
    fades: list[Interval] = field(default_factory=list)
    silences: list[Interval] = field(default_factory=list)
    silence_db_used: float | None = None
    track_warnings: list[str] = field(default_factory=list)

    @property
    def audio_median(self) -> float | None:
        return statistics.median(self.audio_durations) if self.audio_durations else None

    @property
    def matchable_fades(self) -> list[Interval]:
        return [iv for iv in self.fades if iv[1] > LEAD_IN_SEC]

    @property
    def matchable_silences(self) -> list[Interval]:
        return [
            (s, min(e, s + MAX_SILENCE_SPAN))
            for s, e in self.silences
            if e > LEAD_IN_SEC and s > 5.0
        ]


def run_ffprobe(args: list[str]) -> str:
    result = subprocess.run(
        ["ffprobe", "-v", "error", *args],
        capture_output=True,
        text=True,
    )
    if result.returncode != 0:
        raise RuntimeError(result.stderr.strip() or "ffprobe failed")
    return result.stdout


def parse_timestamp(value: str) -> float | None:
    """Parse Matroska DURATION tags like '00:23:41.003000000'."""
    try:
        parts = value.strip().split(":")
        seconds = 0.0
        for part in parts:
            seconds = seconds * 60 + float(part)
        return seconds
    except ValueError:
        return None


def duration_from_stream_info(stream: dict) -> float | None:
    for key, value in (stream.get("tags") or {}).items():
        if key.upper().startswith("DURATION"):
            parsed = parse_timestamp(value)
            if parsed:
                return parsed
    if stream.get("duration") not in (None, "N/A"):
        try:
            return float(stream["duration"])
        except ValueError:
            pass
    return None


def duration_from_packets(path: Path, stream: dict, container_duration: float | None) -> float | None:
    """Fallback: read packets near the end of the file to find the stream's last timestamp."""
    seek_from = max(0.0, (container_duration or 0.0) - 120.0)
    out = run_ffprobe([
        "-select_streams", str(stream["index"]),
        "-read_intervals", f"{seek_from}%",
        "-show_entries", "packet=pts_time,duration_time",
        "-of", "csv=p=0",
        str(path),
    ])
    end = None
    for line in out.splitlines():
        fields = line.strip().split(",")
        try:
            pts = float(fields[0])
        except (ValueError, IndexError):
            continue
        try:
            pkt_dur = float(fields[1])
        except (ValueError, IndexError):
            pkt_dur = 0.0
        end = max(end or 0.0, pts + pkt_dur)
    if end is None:
        return None
    try:
        start = float(stream.get("start_time", 0) or 0)
    except ValueError:
        start = 0.0
    return end - start


def describe_stream(stream: dict) -> str:
    """Short human label such as '#1 aac 2ch eng "Stereo"'."""
    tags = {k.lower(): v for k, v in (stream.get("tags") or {}).items()}
    parts = [f"#{stream.get('index')}", stream.get("codec_name") or "?"]
    if stream.get("codec_type") == "audio" and stream.get("channels"):
        parts.append(f"{stream['channels']}ch")
    if tags.get("language") and tags["language"] != "und":
        parts.append(tags["language"])
    if tags.get("title"):
        parts.append(f'"{tags["title"]}"')
    return " ".join(parts)


def probe(path: Path) -> MediaInfo:
    data = json.loads(run_ffprobe(["-show_streams", "-show_format", "-of", "json", str(path)]))
    info = MediaInfo(path=path)
    try:
        container_duration = float(data.get("format", {}).get("duration"))
    except (TypeError, ValueError):
        container_duration = None

    def stream_duration(stream: dict) -> float | None:
        return duration_from_stream_info(stream) or duration_from_packets(path, stream, container_duration)

    for stream in data.get("streams", []):
        kind = stream.get("codec_type")
        if kind == "video":
            if (stream.get("disposition") or {}).get("attached_pic"):
                continue
            if info.video_duration is None:
                info.video_duration = stream_duration(stream)
                info.video_label = describe_stream(stream)
        elif kind == "audio":
            duration = stream_duration(stream)
            info.audio_tracks.append((describe_stream(stream), duration))
            if duration is not None:
                info.audio_durations.append(duration)
        elif kind == "subtitle":
            info.has_subtitles = True
    return info


def merge_intervals(intervals: list[Interval], max_gap: float = 1.0) -> list[Interval]:
    if not intervals:
        return []
    ordered = sorted(intervals)
    merged: list[Interval] = [ordered[0]]
    for s, e in ordered[1:]:
        ps, pe = merged[-1]
        if s <= pe + max_gap:
            merged[-1] = (ps, max(pe, e))
        else:
            merged.append((s, e))
    return merged


def detect_video_fades(path: Path) -> list[Interval]:
    """Decode reference frames at tiny resolution to find true fades to black."""
    cmd = [
        "ffmpeg", "-nostdin", "-hide_banner",
        "-skip_frame", "noref",
        "-i", str(path),
        "-map", "0:v:0",
        "-vf", "scale=160:-2:flags=fast_bilinear,blackdetect=d=0.20:pix_th=0.07:pic_th=0.999",
        "-an", "-f", "null", "-",
    ]
    res = subprocess.run(cmd, capture_output=True, text=True)
    raw = [(round(float(a), 3), round(float(b), 3)) for a, b in BLACK_RE.findall(res.stderr)]
    return merge_intervals(raw, max_gap=1.0)


def pearson(x: list[float], y: list[float]) -> float:
    n = min(len(x), len(y))
    if n < 20:
        return 1.0
    x, y = x[:n], y[:n]
    mx = sum(x) / n
    my = sum(y) / n
    sxy = sum((a - mx) * (b - my) for a, b in zip(x, y))
    sx = math.sqrt(sum((a - mx) ** 2 for a in x))
    sy = math.sqrt(sum((b - my) ** 2 for b in y))
    return sxy / (sx * sy) if sx > 0 and sy > 0 else 0.0


def extract_silences_from_db(db_series: list[float], threshold_db: float, min_bins: int = 4) -> list[Interval]:
    n = len(db_series)
    quiet = [v <= threshold_db for v in db_series]
    # Bridge single-bin (0.1s) pops inside an otherwise silent break.
    for i in range(1, n - 1):
        if not quiet[i] and quiet[i - 1] and quiet[i + 1]:
            quiet[i] = True
    raw: list[Interval] = []
    i = 0
    while i < n:
        if quiet[i]:
            j = i
            while j < n and quiet[j]:
                j += 1
            if j - i >= min_bins:
                raw.append((round(i * BIN_SEC, 3), round(j * BIN_SEC, 3)))
            i = j
        else:
            i += 1
    return merge_intervals(raw, max_gap=1.0)


def detect_audio_silences(info: MediaInfo) -> tuple[list[Interval], float | None, list[str]]:
    """Decode all audio tracks at 1 kHz mono, check sibling agreement, and find act-break silences."""
    num_tracks = len(info.audio_tracks)
    if num_tracks == 0:
        return [], None, []

    samples_per_bin = int(AUDIO_RATE * BIN_SEC)
    scale = 32768.0 * 32768.0
    tracks_db: list[list[float]] = []

    with tempfile.TemporaryDirectory() as td:
        cmd = ["ffmpeg", "-nostdin", "-v", "error", "-i", str(info.path)]
        pcm_paths = []
        for idx in range(num_tracks):
            pcm = Path(td) / f"a{idx}.pcm"
            pcm_paths.append(pcm)
            cmd += ["-map", f"0:a:{idx}", "-ac", "1", "-ar", str(AUDIO_RATE), "-f", "s16le", str(pcm)]
        subprocess.run(cmd, check=True)

        for pcm in pcm_paths:
            samples = array.array("h", pcm.read_bytes())
            if sys.byteorder != "little":
                samples.byteswap()
            bins: list[float] = []
            for off in range(0, len(samples) - samples_per_bin + 1, samples_per_bin):
                blk = samples[off:off + samples_per_bin]
                ms = sum(x * x for x in blk) / samples_per_bin
                bins.append(10.0 * math.log10(ms / scale + 1e-10))
            tracks_db.append(bins)

    warnings: list[str] = []
    agreeing = list(range(num_tracks))

    if num_tracks >= 2:
        # Compare 1-second loudness envelopes across the main body of the episode.
        coarse: list[list[float]] = []
        min_bins = min(len(t) for t in tracks_db)
        lo = min(int(30 / BIN_SEC), min_bins // 4)
        hi = max(lo + 100, min_bins - int(60 / BIN_SEC))
        for t in tracks_db:
            c = [sum(t[i:i + 10]) / 10.0 for i in range(lo, max(lo + 10, hi - 10), 10)]
            coarse.append(c)

        # Pick the largest mutually-correlated group (r >= 0.45).
        best_group: list[int] = [0]
        for anchor in range(num_tracks):
            group = [anchor] + [
                other for other in range(num_tracks)
                if other != anchor and pearson(coarse[anchor], coarse[other]) >= 0.45
            ]
            if len(group) > len(best_group):
                best_group = group
        agreeing = sorted(best_group)
        for idx in range(num_tracks):
            if idx not in agreeing:
                label = info.audio_tracks[idx][0]
                r_best = max(pearson(coarse[idx], coarse[g]) for g in agreeing)
                warnings.append(
                    f"audio {label} does not match sibling audio track(s) (corr={r_best:.2f})"
                )

    min_len = min(len(tracks_db[i]) for i in agreeing)
    if len(agreeing) >= 3:
        # Second-loudest track at each bin: requires all-but-one tracks to go
        # silent together, so one slightly hissy mix doesn't mask an act break.
        combined = [sorted(tracks_db[s][t] for s in agreeing)[-2] for t in range(min_len)]
        candidates = [-50.0, -47.0, -44.0, -40.0]
        min_needed = 5
        min_bins = 3
    elif len(agreeing) == 2:
        combined = [max(tracks_db[s][t] for s in agreeing) for t in range(min_len)]
        candidates = [-50.0, -47.0, -44.0, -40.0]
        min_needed = 5
        min_bins = 3
    else:
        combined = tracks_db[agreeing[0]][:min_len]
        candidates = [-56.0, -52.0, -48.0, -44.0, -40.0]
        min_needed = 5
        min_bins = 4

    chosen_silences: list[Interval] = []
    chosen_db = candidates[0]
    for db_thresh in candidates:
        sils = extract_silences_from_db(combined, db_thresh, min_bins=min_bins)
        chosen_silences, chosen_db = sils, db_thresh
        interior = [iv for iv in sils if iv[1] > LEAD_IN_SEC and iv[0] > 5.0]
        if len(interior) >= min_needed:
            break

    return chosen_silences, chosen_db, warnings


def cache_file_path() -> Path:
    for base in (Path.home() / ".cache", Path(tempfile.gettempdir())):
        try:
            base.mkdir(parents=True, exist_ok=True)
            probe_file = base / ".mkv_rematch_write_test"
            probe_file.write_text("", encoding="utf-8")
            probe_file.unlink()
            return base / f"mkv_rematch_audio_v{CACHE_VERSION}.json"
        except OSError:
            continue
    return Path(tempfile.gettempdir()) / f"mkv_rematch_audio_v{CACHE_VERSION}.json"


def cache_key(path: Path) -> str:
    st = path.stat()
    return f"{path}:{st.st_size}:{st.st_mtime_ns}"


def load_cache(enabled: bool) -> dict:
    if not enabled:
        return {}
    cp = cache_file_path()
    try:
        return json.loads(cp.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return {}


def save_cache(cache: dict, enabled: bool) -> None:
    if not enabled:
        return
    cp = cache_file_path()
    try:
        cp.write_text(json.dumps(cache), encoding="utf-8")
    except OSError:
        pass


AUDIO_ALGO_VERSION = 2


def analyze_breaks_all(infos: list[MediaInfo], use_cache: bool, workers: int) -> None:
    cache = load_cache(use_cache)
    todo: list[tuple[MediaInfo, bool, bool]] = []
    for info in infos:
        entry = cache.get(cache_key(info.path)) or {}
        has_fades = "fades" in entry
        has_audio = entry.get("audio_ver") == AUDIO_ALGO_VERSION and "silences" in entry
        if has_fades:
            info.fades = [tuple(x) for x in entry["fades"]]
        if has_audio:
            info.silences = [tuple(x) for x in entry["silences"]]
            info.silence_db_used = entry.get("silence_db_used")
            info.track_warnings = entry.get("track_warnings", [])
        if not (has_fades and has_audio):
            todo.append((info, not has_fades, not has_audio))

    if not todo:
        return

    def work(item: tuple[MediaInfo, bool, bool]) -> tuple[list[Interval], list[Interval], float | None, list[str]]:
        info, need_fades, need_audio = item
        print(f"Scanning fades & silences in {info.path.name} ...", file=sys.stderr, flush=True)
        fades = detect_video_fades(info.path) if (need_fades and info.video_duration is not None) else info.fades
        if need_audio:
            silences, db_used, warnings = detect_audio_silences(info)
        else:
            silences, db_used, warnings = info.silences, info.silence_db_used, info.track_warnings
        return fades, silences, db_used, warnings

    with concurrent.futures.ThreadPoolExecutor(max_workers=workers) as pool:
        future_map = {pool.submit(work, item): item[0] for item in todo}
        for fut in concurrent.futures.as_completed(future_map):
            info = future_map[fut]
            fades, silences, db_used, warnings = fut.result()
            info.fades = fades
            info.silences = silences
            info.silence_db_used = db_used
            info.track_warnings = warnings
            cache[cache_key(info.path)] = {
                "fades": fades,
                "audio_ver": AUDIO_ALGO_VERSION,
                "silences": silences,
                "silence_db_used": db_used,
                "track_warnings": warnings,
            }

    save_cache(cache, use_cache)


def interval_gap(a: Interval, b: Interval) -> float:
    if max(a[0], b[0]) <= min(a[1], b[1]):
        return 0.0
    return max(a[0], b[0]) - min(a[1], b[1])


def align_intervals(
    fades: list[Interval],
    silences: list[Interval],
    max_gap: float,
    video_duration: float | None = None,
) -> tuple[list[tuple[Interval, Interval, float]], float]:
    """Optimal 1-to-1 alignment of sorted fade and silence intervals within max_gap.

    Returns (matched_pairs_with_gap, weighted_f1_score). Mid-episode act breaks get
    full weight (1.0); breaks within the first 60s or final 90s get weight 0.5 so
    coincidental end-credit cues cannot outweigh mid-show act breaks.
    """
    m, n = len(fades), len(silences)
    if m == 0 or n == 0:
        return [], 0.0

    def weight(iv: Interval) -> float:
        mid = 0.5 * (iv[0] + iv[1])
        if mid < 60.0:
            return 0.5
        if video_duration is not None and mid > video_duration - 90.0:
            return 0.5
        return 1.0

    w_f = [weight(iv) for iv in fades]
    w_s = [weight(iv) for iv in silences]

    # dp[i][j] = (weighted_matches, -gap_sum, raw_count)
    dp: list[list[tuple[float, float, int]]] = [[(0.0, 0.0, 0)] * (n + 1) for _ in range(m + 1)]
    back: list[list[tuple[int, int] | None]] = [[None] * (n + 1) for _ in range(m + 1)]

    for i in range(m):
        for j in range(n):
            # Option 1: skip fade i or silence j
            if dp[i][j + 1] >= dp[i + 1][j]:
                best = dp[i][j + 1]
                src = (i, j + 1)
            else:
                best = dp[i + 1][j]
                src = (i + 1, j)
            # Option 2: pair fade i with silence j if close enough
            gap = interval_gap(fades[i], silences[j])
            if gap <= max_gap:
                prev = dp[i][j]
                cand = (prev[0] + 0.5 * (w_f[i] + w_s[j]), prev[1] - gap, prev[2] + 1)
                if cand > best:
                    best = cand
                    src = (i, j)
            dp[i + 1][j + 1] = best
            back[i + 1][j + 1] = src

    pairs: list[tuple[Interval, Interval, float]] = []
    i, j = m, n
    while i > 0 and j > 0 and back[i][j] is not None:
        pi, pj = back[i][j]
        if pi == i - 1 and pj == j - 1:
            pairs.append((fades[pi], silences[pj], interval_gap(fades[pi], silences[pj])))
        i, j = pi, pj
    pairs.reverse()

    denom = sum(w_f) + sum(w_s)
    weighted_f1 = (2.0 * dp[m][n][0] / denom) if denom > 0 else 0.0
    return pairs, weighted_f1


def hungarian(cost: list[list[float]]) -> list[int]:
    """Minimum-cost assignment for a square matrix; returns column chosen for each row.

    This is the Hungarian algorithm (Kuhn-Munkres) for the assignment problem,
    hand-written so the script needs no third-party packages. (With SciPy,
    scipy.optimize.linear_sum_assignment does the same job.)
    """
    n = len(cost)
    inf = float("inf")
    u = [0.0] * (n + 1)
    v = [0.0] * (n + 1)
    p = [0] * (n + 1)
    way = [0] * (n + 1)
    for i in range(1, n + 1):
        p[0] = i
        j0 = 0
        minv = [inf] * (n + 1)
        used = [False] * (n + 1)
        while True:
            used[j0] = True
            i0 = p[j0]
            delta = inf
            j1 = 0
            for j in range(1, n + 1):
                if not used[j]:
                    cur = cost[i0 - 1][j - 1] - u[i0] - v[j]
                    if cur < minv[j]:
                        minv[j] = cur
                        way[j] = j0
                    if minv[j] < delta:
                        delta = minv[j]
                        j1 = j
            for j in range(n + 1):
                if used[j]:
                    u[p[j]] += delta
                    v[j] -= delta
                else:
                    minv[j] -= delta
            j0 = j1
            if p[j0] == 0:
                break
        while True:
            j1 = way[j0]
            p[j0] = p[j1]
            j0 = j1
            if j0 == 0:
                break
    assignment = [-1] * n
    for j in range(1, n + 1):
        if p[j]:
            assignment[p[j] - 1] = j - 1
    return assignment


def pair_cost(video: MediaInfo, audio: MediaInfo, mode: str, break_tol: float, same_file: bool) -> float:
    tie_bias = 0.0 if same_file else 1e-6
    fades = video.matchable_fades
    silences = audio.matchable_silences
    use_breaks = mode == "breaks" or (mode == "auto" and len(fades) >= 2 and len(silences) >= 2)
    if use_breaks:
        if not fades or not silences:
            return 10.0 + tie_bias
        pairs, wf1 = align_intervals(fades, silences, break_tol, video.video_duration)
        mean_gap = (sum(g for _, _, g in pairs) / len(pairs)) if pairs else break_tol
        return (1.0 - wf1) + 0.002 * mean_gap + tie_bias
    diff = abs((video.video_duration or 0.0) - (audio.audio_median or 0.0))
    return diff + tie_bias


def match(infos: list[MediaInfo], mode: str, break_tol: float) -> dict[int, int]:
    """Map index of video source -> index of audio source."""
    videos = [i for i, m in enumerate(infos) if m.video_duration is not None]
    audios = [i for i, m in enumerate(infos) if m.audio_median is not None]
    size = max(len(videos), len(audios))
    if size == 0:
        return {}
    big = 1e12
    cost = [[big] * size for _ in range(size)]
    for r, vi in enumerate(videos):
        for c, ai in enumerate(audios):
            cost[r][c] = pair_cost(infos[vi], infos[ai], mode, break_tol, vi == ai)
    assignment = hungarian(cost)
    return {
        videos[r]: audios[c]
        for r, c in enumerate(assignment)
        if r < len(videos) and c < len(audios)
    }


def fmt_time(seconds: float | None) -> str:
    if seconds is None:
        return "n/a"
    sign = "-" if seconds < 0 else ""
    seconds = abs(seconds)
    h, rem = divmod(seconds, 3600)
    m, s = divmod(rem, 60)
    return f"{sign}{int(h)}:{int(m):02d}:{s:06.3f}"


def fmt_mmss(seconds: float) -> str:
    m, s = divmod(seconds, 60)
    return f"{int(m):02d}:{s:04.1f}"


def fmt_interval_list(intervals: list[Interval], video_duration: float | None = None) -> str:
    if not intervals:
        return "(none)"
    parts = []
    for s, e in intervals:
        if e - s > 6.0 and video_duration is not None and s >= video_duration - 5.0:
            parts.append(f"{fmt_mmss(s)}->end")
        else:
            parts.append(f"{fmt_mmss(s)}-{fmt_mmss(e)}")
    return ", ".join(parts)


def print_track_list(info: MediaInfo, show_breaks: bool = False) -> None:
    print(info.path.name)
    video = info.video_duration
    print(f"  video  {info.video_label or '(none)':<32} {fmt_time(video)}")
    if not info.audio_tracks:
        print("  (no audio tracks)")
    for label, duration in info.audio_tracks:
        line = f"  audio  {label:<32} {fmt_time(duration)}"
        if duration is not None and video is not None:
            line += f"  ({duration - video:+.3f}s vs video)"
        print(line)
    if show_breaks:
        print(f"  fades to black ({len(info.matchable_fades)}):    {fmt_interval_list(info.matchable_fades, video)}")
        print(f"  act-break silences ({len(info.matchable_silences)}): {fmt_interval_list(info.silences[1:] if info.silences and info.silences[0][1] <= LEAD_IN_SEC else info.silences, video)}")
        for w in info.track_warnings:
            print(f"  WARNING: {w}")


def print_catalog(infos: list[MediaInfo]) -> None:
    print("\nCatalog of fades to black & act-break silences (MM:SS.s, after 00:15):")
    for info in infos:
        vd = info.video_duration
        fades = info.matchable_fades
        shown_silences = [iv for iv in info.silences if iv[1] > LEAD_IN_SEC and iv[0] > 5.0]
        db_note = f" @ {info.silence_db_used:.0f} dB" if info.silence_db_used is not None else ""
        print(f"\n  {info.path.name}  (video {fmt_time(vd)}, {len(info.audio_tracks)} audio track(s))")
        print(f"    video fades ({len(fades):>2}):       {fmt_interval_list(fades, vd)}")
        print(f"    audio silences ({len(shown_silences):>2}{db_note}): {fmt_interval_list(shown_silences, vd)}")
        for w in info.track_warnings:
            print(f"    WARNING: {w}")


def output_path_for(video_path: Path) -> Path:
    return video_path.with_name(f"{video_path.stem}{SUFFIX}.mkv")


def remux(video: MediaInfo, audio: MediaInfo, subs_from: str, out_path: Path) -> bool:
    cmd = ["ffmpeg", "-hide_banner", "-nostdin", "-n", "-loglevel", "error", "-stats",
           "-i", str(video.path), "-i", str(audio.path),
           "-map", "0:v", "-map", "1:a"]
    attach_from = "0"
    if subs_from == "video":
        cmd += ["-map", "0:s?"]
    elif subs_from == "audio":
        cmd += ["-map", "1:s?"]
        attach_from = "1"
    cmd += ["-map", f"{attach_from}:t?",
            "-map_metadata", "0", "-map_chapters", "0",
            "-c", "copy", "-max_interleave_delta", "0",
            str(out_path)]
    print(f"\n==> {out_path.name}")
    print("    " + " ".join(f'"{c}"' if " " in c else c for c in cmd), flush=True)
    result = subprocess.run(cmd)
    if result.returncode != 0:
        print(f"    !! ffmpeg failed (exit {result.returncode})", file=sys.stderr)
        if out_path.exists():
            out_path.unlink()
        return False
    return True


def ask(prompt: str, choices: str, default: str) -> str:
    try:
        answer = input(prompt).strip().lower()
    except EOFError:
        return default
    return answer[:1] if answer and answer[0] in choices else default


@dataclass
class Check:
    name: str
    ok: bool
    detail: str
    purpose: str
    needed: bool = True   # False when the requested operation doesn't need it


def _tool_version(tool: str) -> str:
    try:
        out = subprocess.run([tool, "-version"], capture_output=True, text=True, timeout=20).stdout
    except (OSError, subprocess.SubprocessError):
        return "version unknown"
    first = out.splitlines()[0] if out else ""
    m = re.match(r"\S+ version (\S+)", first)
    return m.group(1) if m else (first or "version unknown")


def _ffmpeg_names(flag: str) -> set[str]:
    """Names listed by 'ffmpeg -filters' / 'ffmpeg -muxers' (second column of each row)."""
    try:
        out = subprocess.run(["ffmpeg", "-hide_banner", flag], capture_output=True, text=True, timeout=30).stdout
    except (OSError, subprocess.SubprocessError):
        return set()
    names = set()
    for line in out.splitlines():
        parts = line.split()
        if len(parts) >= 2:
            names.add(parts[1])
    return names


def run_checks(need_filters: bool = True, need_muxer: bool = True) -> list[Check]:
    checks = [Check(
        f"Python {MIN_PYTHON[0]}.{MIN_PYTHON[1]}+", True,
        "found " + ".".join(str(x) for x in sys.version_info[:3]),
        "runs this script",
    )]
    ffmpeg_path = shutil.which("ffmpeg")
    ffprobe_path = shutil.which("ffprobe")
    checks.append(Check(
        "ffprobe on PATH", bool(ffprobe_path),
        f"{ffprobe_path} (version {_tool_version('ffprobe')})" if ffprobe_path else "not found",
        "reads stream durations and track details",
    ))
    checks.append(Check(
        "ffmpeg on PATH", bool(ffmpeg_path),
        f"{ffmpeg_path} (version {_tool_version('ffmpeg')})" if ffmpeg_path else "not found",
        "scans video/audio and writes the corrected files",
    ))
    if ffmpeg_path:
        filters = _ffmpeg_names("-filters")
        muxers = _ffmpeg_names("-muxers")
        have_filters = {"blackdetect", "scale"} <= filters
        have_muxer = "matroska" in muxers
        filters_detail = "blackdetect and scale filters available" if have_filters else \
            "this ffmpeg build lacks the blackdetect and/or scale filter"
        muxer_detail = "Matroska (.mkv) muxer available" if have_muxer else \
            "this ffmpeg build cannot write .mkv files"
    else:
        have_filters = have_muxer = False
        filters_detail = muxer_detail = "cannot check (ffmpeg not found)"
    checks.append(Check("ffmpeg blackdetect filter", have_filters, filters_detail,
                        "finds fades to black in the video", needed=need_filters))
    checks.append(Check("ffmpeg Matroska muxer", have_muxer, muxer_detail,
                        "writes the corrected .mkv files", needed=need_muxer))
    return checks


def install_help(failed: list[Check]) -> str:
    """Platform-specific instructions for whatever is missing."""
    lines: list[str] = []
    missing_ffmpeg = any(c.name.startswith("ff") for c in failed)
    if any(c.name.startswith("Python") for c in failed):
        lines += [
            f"  - Python {MIN_PYTHON[0]}.{MIN_PYTHON[1]} or newer: https://www.python.org/downloads/"
            + ("   (or: brew install python)" if sys.platform == "darwin" else ""),
        ]
    if missing_ffmpeg:
        lines.append("  - ffmpeg (this one package provides both ffmpeg and ffprobe). Install it with:")
        if sys.platform == "darwin":
            lines += ["        brew install ffmpeg          (Homebrew, https://brew.sh)",
                      "        or: sudo port install ffmpeg (MacPorts)"]
        elif sys.platform.startswith("linux"):
            lines += ["        sudo apt install ffmpeg      (Debian / Ubuntu / Mint)",
                      "        sudo dnf install ffmpeg      (Fedora; enable RPM Fusion first)",
                      "        sudo pacman -S ffmpeg        (Arch / Manjaro)"]
        elif sys.platform in ("win32", "cygwin"):
            lines += ["        winget install Gyan.FFmpeg",
                      "        or: choco install ffmpeg     (Chocolatey)"]
        else:
            lines.append("        use your system's package manager")
        lines += ["        Other platforms / static builds: https://ffmpeg.org/download.html",
                  "        Afterwards open a NEW terminal and check that 'ffmpeg -version' and",
                  "        'ffprobe -version' both work. If the filter/muxer check still fails, your",
                  "        ffmpeg build is unusually stripped down; install a full build (e.g. the",
                  "        Homebrew/Gyan one above)."]
    return "\n".join(lines)


def format_checks(checks: list[Check]) -> str:
    width = max(len(c.name) for c in checks)
    rows = []
    for c in checks:
        mark = "[OK]     " if c.ok else "[MISSING]"
        rows.append(f"  {mark} {c.name:<{width}}  {c.detail}\n"
                    f"            {'':<{width}}  (used for: {c.purpose})")
    return "\n".join(rows)


def requirements_report() -> str:
    checks = run_checks()
    failed = [c for c in checks if not c.ok]
    out = ["REQUIREMENTS (checked just now, on this machine)", format_checks(checks), ""]
    if failed:
        out += [f"  >>> {len(failed)} requirement(s) NOT satisfied - the script cannot do its job yet. "
                "Set them up:", install_help(failed), ""]
    else:
        out += ["  All requirements are satisfied - you are ready to run it.", ""]
    out += ["  No Python packages are needed (standard library only); nothing to pip install.",
            "  Enough free disk space next to your videos for the corrected copies is also needed:",
            "  each is a full stream-copy of the video plus the audio, roughly the size of the original."]
    return "\n".join(out)


def cache_summary() -> str:
    path = Path.home() / ".cache" / f"mkv_rematch_audio_v{CACHE_VERSION}.json"
    try:
        state = f"exists, {len(json.loads(path.read_text(encoding='utf-8')))} file(s) cached" if path.exists() \
            else "not created yet"
    except (OSError, json.JSONDecodeError):
        state = "unreadable (it will be rebuilt)"
    return f"{path}  [{state}]"


def build_description(prog: str) -> str:
    return f"""\
{prog} - find and fix MKV files whose audio tracks were swapped between episodes

WHAT IT DOES
  Some rips (typically from multi-episode Blu-ray discs) end up with the audio -
  and often the subtitles - of a DIFFERENT episode than the picture they are
  stored with: the file for S02E15 shows S02E15's picture but plays S02E16's
  sound. Give this script any number of .mkv files from the same set. It works
  out which audio belongs with which video, shows you the proposed re-matching,
  and - only if you say yes - writes NEW files that pair each video with its
  correct audio.

  Your original files are never modified, moved or overwritten.

HOW TO RUN IT
  ./{prog} [options] FILE.mkv [FILE.mkv ...]
  (or:  python3 {prog} ...   - if "Permission denied", run  chmod +x {prog}  once)
  Run it with no arguments, or with -h, to see this text again.

HOW IT WORKS
  1. Probe     ffprobe reads every file: the first video stream and all audio
               tracks, with their durations (used for --list and as a fallback).
  2. Catalog   Picture and sound of one episode share "fingerprints": the act
               breaks of a TV episode fade the picture to black and silence the
               sound at the same moments. Each file is scanned for both:
                 - Video: ffmpeg decodes only the reference frames, shrunk to
                   160 px wide, and runs its blackdetect filter with a strict
                   threshold, so dark scenes (space, night) are not mistaken
                   for fades. Fades shorter than 0.2 s are ignored.
                 - Audio: every audio track is decoded to 1 kHz mono and its
                   loudness measured in 0.1 s steps. Tracks of one file must
                   agree with each other (otherwise a WARNING is shown); their
                   quiet stretches (about 0.3 s or longer, starting at -50 dB
                   and relaxing toward -40 dB if too few are found) become the
                   file's act-break silences.
               The first 15 s of each episode are ignored (they are always
               black/silent at the start).
  3. Match     Every video is compared against every file's audio: the fades
               and silences are lined up in order, and each pair scores how many
               fades fall within --break-tolerance seconds of a silence. Breaks
               in the first minute and the last 90 s count half (credits and
               cold opens are less distinctive). The best OVERALL assignment is
               then chosen (so each audio set is used exactly once). Ties
               favour a file keeping its own audio. If a video or audio has
               fewer than 2 detected fades/silences (a movie, a show without
               act breaks) the script falls back to comparing stream durations
               instead - which cannot tell apart episodes of equal length.
               Use --mode to force either method.
  4. Review    The catalog and the proposal are printed: for each video, which
               file's audio it should get, how many fades matched, and warnings
               (LOW CONFIDENCE if few fades matched, AMBIGUOUS if another
               file's audio fits almost as well, track-mismatch warnings).
  5. Remux     After confirmation each corrected file is built with ffmpeg
               using -c copy (no re-encoding, so it is fast and lossless):
                 video, chapters, file metadata    <- the video file
                 ALL audio tracks                  <- the matched audio file
                 subtitles and attachments         <- chosen with --subs-from
               Output is named "<video file name>--corrected.mkv" in the same
               folder as the video file. An existing output is never overwritten.

  All audio tracks of a file move together as a set; the script does not fix
  per-track problems or audio/video sync offsets."""


def build_epilog(prog: str) -> str:
    prog = "./" + prog
    return f"""\
EXAMPLES
  Show what is wrong, change nothing (recommended first step):
      {prog} --dry-run ~/Downloads/*S02E*.mkv

  Fix a set of episodes, asking before writing anything. Use --subs-from audio
  when the subtitles were swapped together with the audio:
      {prog} --subs-from audio ~/Downloads/*S02E*.mkv

  Same, but without the confirmation prompt:
      {prog} --subs-from audio --yes ~/Downloads/*S02E1*.mkv

  Just list each file's video/audio durations (plus the catalog with --breaks):
      {prog} --list episode.mkv
      {prog} --list --breaks *.mkv

  Re-scan everything instead of using the cache, with 2 files scanned at once:
      {prog} --no-cache --jobs 2 *.mkv

  Several files at once is the whole point: every video's correct audio has to
  be inside the batch you pass in. Pass the full set of episodes that could
  have been mixed up.

{requirements_report()}

THINGS TO KNOW
  - Speed: scanning is dominated by decoding the video, roughly a minute per
    45-minute episode; up to --jobs files are scanned in parallel. Results are
    cached, so re-running (for example to do the actual remux after a
    --dry-run) is nearly instant.
  - Cache file: {cache_summary()}
    It is keyed by each file's path, size and modification time, so edited
    files are re-scanned automatically; --no-cache ignores it.
  - Only files ending in .mkv are processed; files already named
    "*--corrected.mkv" are skipped (except by --list).
  - Subtitles: if --subs-from is left at its default (video) and the subtitles
    were swapped along with the audio, the corrected file keeps the wrong
    subtitles. Check a corrected file's subtitles before deleting originals.
  - Check the result: play a minute near the end of a corrected file, or run
    "{prog} --list yourfile--corrected.mkv" - the audio should now end together
    with the picture.
  - Accuracy: matching works best when the episodes have clear fade/silence act
    breaks. Heed LOW CONFIDENCE / AMBIGUOUS warnings; answer 's' at the prompt
    to approve swaps one at a time.

EXIT STATUS
  0  finished normally (including "nothing to fix", --dry-run and this help)
  1  nothing usable to process, a requirement is missing, or a remux failed
  2  bad command-line usage"""


def print_full_help(parser: argparse.ArgumentParser) -> None:
    prog = Path(sys.argv[0]).name or "mkv_rematch_audio.py"
    parser.prog = prog
    parser.description = build_description(prog)
    parser.epilog = build_epilog(prog)
    print(parser.format_help())


def require_or_exit(args: argparse.Namespace) -> bool:
    """Check requirements for the requested operation; explain how to fix and return False if unmet."""
    wants_breaks = args.mode in ("auto", "breaks") if not args.list else args.breaks
    writes_files = not args.list and not args.dry_run
    checks = run_checks(need_filters=wants_breaks, need_muxer=writes_files)
    failed = [c for c in checks if c.needed and not c.ok]
    if not failed:
        return True
    print("ERROR: this script's requirements are not satisfied:\n", file=sys.stderr)
    print(format_checks([c for c in checks if c.needed]), file=sys.stderr)
    print("\nSet them up:\n" + install_help(failed), file=sys.stderr)
    print(f"\nThen run it again. Run '{Path(sys.argv[0]).name} -h' for the full requirements checklist.",
          file=sys.stderr)
    return False


def main() -> int:
    parser = argparse.ArgumentParser(
        formatter_class=argparse.RawDescriptionHelpFormatter, add_help=False,
        usage="%(prog)s [options] FILE.mkv [FILE.mkv ...]",
    )
    parser.add_argument("-h", "--help", action="store_true",
                        help="show this detailed help (and check the requirements), then exit")
    parser.add_argument("files", nargs="*", type=Path, metavar="FILE", help="MKV files to analyze")
    parser.add_argument("-m", "--mode", choices=["auto", "breaks", "duration"], default="auto",
                        help="matching strategy: 'auto' uses act-break fades/silences when >=2 fades exist "
                             "and falls back to stream duration otherwise (default: auto)")
    parser.add_argument("-b", "--break-tolerance", type=float, default=2.5,
                        help="max seconds between a video fade and an audio silence to count as aligned (default: 2.5)")
    parser.add_argument("-t", "--tolerance", type=float, default=1.0,
                        help="duration-mode tolerance in seconds (default: 1.0)")
    parser.add_argument("--subs-from", choices=["video", "audio", "none"], default="video",
                        help="which source file to take subtitles/attachments from (default: video)")
    parser.add_argument("-j", "--jobs", type=int, default=max(1, min(3, (os.cpu_count() or 4) // 2)),
                        help="parallel files to scan at once (default: up to 3)")
    parser.add_argument("--no-cache", action="store_true", help="re-scan fades and silences ignoring cached results")
    parser.add_argument("-y", "--yes", action="store_true", help="create all proposed files without prompting")
    parser.add_argument("-n", "--dry-run", action="store_true", help="only show the catalog and proposal")
    parser.add_argument("-l", "--list", action="store_true",
                        help="just list the video duration and each audio track's duration "
                             "(and its difference from the video) for each file, then exit")
    parser.add_argument("--breaks", action="store_true",
                        help="with --list, also scan and show each file's fades to black and act-break silences")
    args = parser.parse_args()

    if args.help or not args.files:
        print_full_help(parser)
        return 0
    if not require_or_exit(args):
        return 1

    paths: list[Path] = []
    for p in args.files:
        resolved = p.resolve()
        if not resolved.is_file():
            print(f"Skipping (not a file): {p}", file=sys.stderr)
        elif resolved.suffix.lower() != ".mkv":
            print(f"Skipping (not an .mkv file): {p.name}", file=sys.stderr)
        elif resolved.stem.endswith(SUFFIX) and not args.list:
            print(f"Skipping (already a corrected output): {p.name}", file=sys.stderr)
        elif resolved not in paths:
            paths.append(resolved)
    if not paths:
        return 1

    infos: list[MediaInfo] = []
    for path in paths:
        print(f"Probing {path.name} ...", file=sys.stderr)
        try:
            infos.append(probe(path))
        except RuntimeError as exc:
            print(f"  could not probe: {exc}", file=sys.stderr)
    if not infos:
        return 1

    if args.list:
        if args.breaks:
            analyze_breaks_all(infos, use_cache=not args.no_cache, workers=args.jobs)
        for i, m in enumerate(infos):
            if i:
                print()
            print_track_list(m, show_breaks=args.breaks)
        return 0

    need_breaks = args.mode in ("auto", "breaks")
    if need_breaks:
        analyze_breaks_all(infos, use_cache=not args.no_cache, workers=args.jobs)
        print_catalog(infos)
    else:
        print("\nMeasured durations:")
        name_width = max(len(m.path.name) for m in infos)
        for m in infos:
            line = f"  {m.path.name:<{name_width}}  video {fmt_time(m.video_duration)}  audio median {fmt_time(m.audio_median)}"
            if len(m.audio_durations) > 1:
                spread = max(m.audio_durations) - min(m.audio_durations)
                line += f"  ({len(m.audio_durations)} tracks"
                line += f", WARNING: tracks differ by {spread:.3f}s)" if spread > args.tolerance else ")"
            print(line)

    for m in infos:
        if m.video_duration is None:
            print(f"  NOTE: no video duration for {m.path.name}; it can only donate audio.")
        if m.audio_median is None:
            print(f"  NOTE: no audio tracks in {m.path.name}; it can only donate video.")

    pairs = match(infos, args.mode, args.break_tolerance)
    jobs: list[tuple[MediaInfo, MediaInfo]] = []
    print("\nProposed matching (video <- audio):")
    for vi in sorted(pairs, key=lambda i: infos[i].path.name):
        video, audio = infos[vi], infos[pairs[vi]]
        fades = video.matchable_fades
        silences = audio.matchable_silences
        used_breaks = args.mode == "breaks" or (args.mode == "auto" and len(fades) >= 2 and len(silences) >= 2)
        flags: list[str] = list(audio.track_warnings)

        if used_breaks:
            aligned, wf1 = align_intervals(fades, silences, args.break_tolerance, video.video_duration)
            detail = f"matched {len(aligned)}/{len(fades)} video fades, {len(aligned)}/{len(silences)} audio silences (score {wf1:.0%})"
            if vi != pairs[vi]:
                own_aligned, _ = align_intervals(fades, video.matchable_silences, args.break_tolerance, video.video_duration)
                detail += f"  [own audio only matched {len(own_aligned)}/{len(fades)}]"
            if len(aligned) < 3 or (fades and len(aligned) / len(fades) < 0.5):
                flags.append(f"LOW CONFIDENCE: only {len(aligned)}/{len(fades)} video fades matched")
            rivals = []
            for ai, m in enumerate(infos):
                if ai == pairs[vi] or not m.matchable_silences:
                    continue
                r_aligned, r_wf1 = align_intervals(fades, m.matchable_silences, args.break_tolerance, video.video_duration)
                if len(r_aligned) >= 3 and r_wf1 >= wf1 - 0.10:
                    rivals.append(f"{m.path.name} ({len(r_aligned)}/{len(fades)})")
            if rivals:
                flags.append("AMBIGUOUS: also close to " + ", ".join(rivals))
        else:
            diff = (audio.audio_median or 0.0) - (video.video_duration or 0.0)
            detail = f"duration diff {diff:+.3f}s (fallback: <2 fades)"
            if abs(diff) > args.tolerance:
                flags.append(f"LOW CONFIDENCE: off by {diff:+.3f}s")
            rivals = [
                m.path.name for ai, m in enumerate(infos)
                if ai != pairs[vi] and m.audio_median is not None
                and abs(m.audio_median - (video.video_duration or 0.0)) <= args.tolerance
            ]
            if rivals:
                flags.append("AMBIGUOUS: audio of " + ", ".join(rivals) + " is also within tolerance")

        status = "already matched" if vi == pairs[vi] else "SWAP"
        print(f"  [{status}] {video.path.name}")
        print(f"      <- audio from {audio.path.name}  ({detail})")
        for flag in flags:
            print(f"      {flag}")
        if vi != pairs[vi]:
            jobs.append((video, audio))

    unmatched = [m.path.name for i, m in enumerate(infos) if m.video_duration is not None and i not in pairs]
    for name in unmatched:
        print(f"  [no audio available] {name}")

    if not jobs:
        print("\nNothing to fix: every video already has its best-matching audio.")
        return 0
    if args.dry_run:
        print(f"\nDry run: {len(jobs)} corrected file(s) would be created.")
        return 0

    selected = jobs
    if not args.yes:
        choice = ask(f"\nCreate {len(jobs)} corrected file(s)? [y]es all / [s]elect individually / [N]o: ", "ysn", "n")
        if choice == "n":
            print("No files written.")
            return 0
        if choice == "s":
            selected = [
                (v, a) for v, a in jobs
                if ask(f"  {v.path.name} <- audio of {a.path.name}? [y/N]: ", "yn", "n") == "y"
            ]

    written = skipped = failures = 0
    for video, audio in selected:
        out_path = output_path_for(video.path)
        if out_path.exists():
            print(f"\nSkipping {out_path.name}: file already exists.")
            skipped += 1
        elif remux(video, audio, args.subs_from, out_path):
            written += 1
        else:
            failures += 1
    print(f"\nDone. {written} written, {skipped} skipped, {failures} failed.")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
