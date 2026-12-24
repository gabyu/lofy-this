#!/bin/bash
# Benchmark : excerpt x format x preset -> size, time, avg CPU, VMAF. Writes benchmark/local/results.csv
# usage: scripts/benchmark.sh [--seconds N] [--formats "h264 h265 av1"] [--modes "normal slow"] [--clips "glob"]
# Target size per excerpt = the 2 h film target scaled to the excerpt length (same bitrate as a 2 h film).
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; LOFY="$ROOT/.build/debug/lofy"; DIR="$ROOT/benchmark/local"
SECS=0; FORMATS="h264 h265 av1"; MODES="normal slow"; CLIPS="$DIR/[A-Z]-*"
while [ $# -gt 0 ]; do case "$1" in --seconds) SECS=$2; shift 2;; --formats) FORMATS=$2; shift 2;; --modes) MODES=$2; shift 2;; --clips) CLIPS=$2; shift 2;; *) echo "bad arg $1"; exit 2;; esac; done
OUT="$DIR/out"; mkdir -p "$OUT"; CSV="$DIR/results.csv"
[ -f "$CSV" ] || echo "clip,format,mode,target_mb,size_mb,under_target,encode_s,cpu_avg_pct,vmaf_mean,vmaf_min,vmaf_p1" > "$CSV"
for clip in $CLIPS; do
  [ -f "$clip" ] || continue
  case "$clip" in *.lofy.*|*.part) continue;; esac   # never treat our own outputs as source clips
  name=$(basename "${clip%.*}"); dur=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$clip")
  [ "$SECS" != 0 ] && dur=$SECS
  for fmt in $FORMATS; do for mode in $MODES; do
    # resume: skip combinations already measured
    if grep -q "^$name,$fmt,$mode,[0-9]*,[0-9.]*," "$CSV" 2>/dev/null; then continue; fi
    case $fmt in h264) tgt=2500;; *) tgt=2000;; esac
    tmb=$(python3 -c "print(max(1,round($tgt*$dur/7200)))")
    args=(encode "$clip" --format $fmt --target-mb $tmb); [ $mode = slow ] && args+=(--slow)
    [ "$SECS" != 0 ] && args+=(--sample-start 0 --sample-seconds $SECS)
    ext=$([ $fmt = h264 ] && echo mp4 || echo mkv)
    suffix=$([ $fmt = h264 ] && echo lofy.mp4 || echo lofy.$fmt.mkv)
    args+=(--margin 0)     # raw cap: the benchmark measures the encoder's overshoot
    rm -f "${clip%.*}.$suffix"
    tfile=$(mktemp); /usr/bin/time -l -o "$tfile" "$LOFY" "${args[@]}" >/dev/null 2>&1; rc=$?
    produced="${clip%.*}.$suffix"
    if [ $rc -ne 0 ] || [ ! -f "$produced" ]; then echo "$name,$fmt,$mode,$tmb,FAILED,,,,,," >> "$CSV"; rm -f "$tfile"; continue; fi
    read real user sys < <(grep -E "real.*user.*sys" "$tfile" | awk '{print $1, $3, $5}')
    cpu=$(python3 -c "print(round(($user+$sys)/$real*100))"); rm -f "$tfile"
    final="$OUT/$name.$fmt.$mode.$ext"; mv "$produced" "$final"
    size=$(python3 -c "import os;print(round(os.path.getsize('$final')/1e6,1))")
    under=$(python3 -c "print('yes' if $size<=$tmb else 'NO')")
    # Frames are paired by number, not by timestamp: MKV rounds times to 1 ms and MP4 does not, which paired
    # the wrong frames across containers (scores as low as 12 for a good encode).
    # VMAF vs the same span of the source (every 5th frame for speed; default model, 1080p viewing: indicative at 4K)
    lim=(); [ "$SECS" != 0 ] && lim=(-t $SECS)
    log=$(mktemp)
    ffmpeg -hide_banner -loglevel error -y -i "$final" ${lim[@]+"${lim[@]}"} -i "$clip" ${lim[@]+"${lim[@]}"} \
      -lavfi "[0:v:0]format=yuv420p10le,settb=AVTB,setpts=N/FRAME_RATE/TB[d];[1:v:0]format=yuv420p10le,settb=AVTB,setpts=N/FRAME_RATE/TB[r];[d][r]libvmaf=n_threads=10:n_subsample=5:log_fmt=json:log_path=$log" -f null - 2>/dev/null
    read vm vmin vp1 < <(python3 - "$log" <<'PY'
import json,sys
try:
    d=json.load(open(sys.argv[1])); fr=sorted(f['metrics']['vmaf'] for f in d['frames'])
    print(round(d['pooled_metrics']['vmaf']['mean'],2), round(fr[0],2), round(fr[max(0,len(fr)//100)],2))
except Exception: print("NA NA NA")
PY
)
    rm -f "$log"
    echo "$name,$fmt,$mode,$tmb,$size,$under,$real,$cpu,$vm,$vmin,$vp1" | tee -a "$CSV"
  done; done
done
