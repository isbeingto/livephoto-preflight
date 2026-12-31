#!/bin/bash
# End-to-end test with synthetic footage: a textured disc over a gradient. Needs ffmpeg.
set -euo pipefail
cd "$(dirname "$0")/.."
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export LC_ALL=C; bad=0
ffmpeg -v error -f lavfi -i "color=gray:s=300x300,format=rgba,geq=r='150+45*sin(X/19+3*sin(Y/31))+45*sin(hypot(X-60,Y-210)/9)':g='140+60*sin(hypot(X-220,Y-70)/13)':b='100+50*cos(Y/23+2*sin(X/41))':a='255*clip((140-hypot(X-150,Y-150))/12,0,1)'" -frames:v 1 "$T/disc.png"
clip() { # name, pixels per second, extra filter
  ffmpeg -v error -f lavfi -i "gradients=s=720x1560:c0=0x283048:c1=0x859398:x0=0:y0=0:x1=0:y1=1560:speed=0.00001:r=30:d=3" -loop 1 -framerate 30 -i "$T/disc.png" \
    -filter_complex "[0][1]overlay=x=210:y='1100-$2*(t-1)':shortest=1${3:-},format=yuv420p" -t 2.5 -c:v libx264 -crf 12 "$T/$1.mp4"; }
clip calm 150 & clip fast 1200 & clip flash 150 ",eq=brightness='if(gte(t,1.3),0.18,0)':eval=frame" &
clip dark 150 ",eq=brightness='if(gte(t,1.3),-0.15,0)':eval=frame" & wait
expect() { # label, wanted exit code, wanted text, command...
  local label=$1 code=$2 text=$3 rc=0 out; shift 3; out=$("$@" 2>&1) || rc=$?
  if [ $rc = "$code" ] && grep -Eq "$text" <<<"$out"; then echo "pass  $label"; else echo "FAIL  $label (exit $rc)"; echo "$out"; bad=1; fi; }
P=build/preflight L=build/livepack
for n in calm fast flash dark; do $L "$T/$n.mp4" --cover 1.5 --out "$T" --name $n >/dev/null; done
expect "calm clip passes"            0 "LOOKS GOOD"                 $P "$T/calm.pvt"
expect "fast clip is flagged"        0 "WARN +smoothness"           $P "$T/fast.pvt"
expect "brightness jump is caught"   1 "FAIL +brightness"           $P "$T/flash.pvt"
expect "smooth.sh runs"              0 "cover at 1.00"              ./smooth.sh "$T/fast.mp4" "$T/fixed.mov" --cover 1.5 --slow 4
expect "smoothed clip packs"         0 "cover at 1.00"              $L "$T/fixed.mov" --cover 1 --out "$T" --name fixed
expect "smoothed clip passes"        0 "ok +smoothness"             $P "$T/fixed.pvt"
expect "sudden darkening only warns" 0 "WARN +darkening"            $P "$T/dark.pvt"
mkdir "$T/junk"; echo x > "$T/junk/a.mov"; echo x > "$T/junk/a.heic"
expect "junk files are refused"      1 "LIKELY REFUSED"             $P "$T/junk"
expect "missing file is named"       2 "cannot read nope.mov"       $L nope.mov --cover 1
ffmpeg -v error -i "$T/calm.mp4" -f lavfi -i "sine=d=5" -c:v copy "$T/audio.mov"
expect "cover in audio-only tail"    2 "past the end"               ./smooth.sh "$T/audio.mov" "$T/x.mov" --cover 4
expect "missing folder is named"     2 "does not exist"             ./smooth.sh "$T/calm.mp4" "$T/nodir/x.mov" --cover 1.5
mkdir "$T/mixed"; cp "$T/calm.pvt/calm.MOV" "$T/fast.pvt/fast.HEIC" "$T/mixed"
expect "mismatched pair is caught"   1 "FAIL +pairing"              $P "$T/mixed"
expect "works without private API"   0 "check did not run"        env PREFLIGHT_NO_PRIVATE=1 $P "$T/calm.pvt"
expect "early cover is refused"      2 "at least 0.5"               $L "$T/calm.mp4" --cover 0.2 --out "$T" --name early
expect "existing output is kept"     2 "already exists"             $L "$T/calm.mp4" --cover 1.5 --out "$T" --name calm
expect "late cover is refused"       2 "past the end"               $L "$T/calm.mp4" --cover 9 --out "$T" --name late
# Grey level follows time, so the packed cover shows which moment was used.
lum() { ffmpeg -v error -i "$1" -vf "select='gte(t,$2-0.001)',signalstats,metadata=print:key=lavfi.signalstats.YAVG:file=-" -frames:v 1 -f null - | sed -n 's/.*YAVG=//p' | head -1; }
rate() { ffmpeg -v error -f lavfi -i "color=gray:s=160x320:r=$1:d=3,format=yuv420p,geq=lum='30+T*60':cb=128:cr=128" -c:v libx264 -crf 5 "$T/r$1.mp4"
  $L "$T/r$1.mp4" --cover 1 --out "$T" --name "r$1" >/dev/null; }
rate 24 & rate 25 & rate 60 & wait
for r in 24 25 60; do
  a=$(lum "$T/r$r.mp4" 1.0); b=$(lum "$T/r$r.pvt/r$r.MOV" 1.0)
  expect "$r fps cover is the right moment" 0 "^ok" awk -v a="$a" -v b="$b" 'BEGIN{d=a-b; if (a!="" && b!="" && d<3 && d>-3) print "ok"; else {print "source " a ", packed " b; exit 1}}'
done
ffmpeg -v error -i "$T/calm.mp4" -c copy -metadata location="+12.3456+065.4321/" -movflags use_metadata_tags "$T/gps.mov"
./smooth.sh "$T/gps.mov" "$T/clean.mov" --cover 1.5 >/dev/null
if ffprobe -v error -show_entries format_tags "$T/clean.mov" | grep -q 12.3456; then echo "FAIL  location is removed"; bad=1; else echo "pass  location is removed"; fi
if [ -n "${KEEP:-}" ]; then cp -R "$T/." "$KEEP"; fi      # KEEP=dir keeps the clips for inspection
exit $bad
