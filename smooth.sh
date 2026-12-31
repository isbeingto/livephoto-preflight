#!/bin/bash
# smooth.sh: re-time a video so its Lock Screen motion looks smoother.
# It slows the moment before the cover, eases it to a stop, fills in frames and adds motion blur.
# Works on finished footage, so it can smear on fast or complex motion. Needs ffmpeg.
set -euo pipefail
usage() { cat <<'U'
usage: ./smooth.sh INPUT OUTPUT.mov --cover SECONDS [--slow 2] [--blur 0.75]

  --cover  moment in INPUT where the wallpaper comes to rest
  --slow   2 = about half as much movement per frame (1 to 8)
  --blur   motion blur as a share of one frame: 0, 0.25, 0.5, 0.75 or 1

The cover is always at 1.0 s in OUTPUT. Then run: build/livepack OUTPUT.mov --cover 1
U
}
die() { echo "smooth.sh: $*" >&2; exit 2; }
IN= OUT= COVER= SLOW=2 BLUR=0.75
while [ $# -gt 0 ]; do case "$1" in
  --cover|--slow|--blur) [ $# -ge 2 ] || die "$1 needs a value"
    [[ $2 =~ ^[0-9]*\.?[0-9]+$ ]] || die "$1 must be a number"
    case "$1" in --cover) COVER=$2;; --slow) SLOW=$2;; --blur) BLUR=$2;; esac; shift 2;;
  -h|--help) usage; exit 0;;
  -*) die "unknown option $1";;
  *) if [ -z "$IN" ]; then IN=$1; elif [ -z "$OUT" ]; then OUT=$1; else die "unexpected argument $1"; fi; shift;;
esac; done
[ -n "$IN" ] && [ -n "$OUT" ] && [ -n "$COVER" ] || { usage >&2; exit 2; }
command -v ffmpeg >/dev/null && command -v ffprobe >/dev/null || die "ffmpeg is required (brew install ffmpeg)"
[ -f "$IN" ] || die "cannot read $IN"
[ ! -e "$OUT" ] || die "$OUT already exists"
case "$OUT" in *.mov|*.MOV|*.mp4|*.MP4) ;; *) die "OUTPUT must end in .mov or .mp4";; esac
awk "BEGIN{exit !($SLOW>=1 && $SLOW<=8 && $BLUR<=1)}" || die "--slow must be 1 to 8 and --blur 0 to 1"
probe() { ffprobe -v error -select_streams v:0 -show_entries "$1" -of default=nw=1:nk=1 "$IN" 2>/dev/null | head -1 || true; }
LEN=$(probe stream=duration); case "$LEN" in ""|N/A) LEN=$(probe format=duration);; esac
[ -n "$LEN" ] || die "$IN has no video that ffmpeg can open"
[ -d "$(dirname "$OUT")" ] || die "folder $(dirname "$OUT") does not exist"
case "$(probe stream=color_transfer)" in smpte2084|arib-std-b67) die "HDR video is not supported; convert it to SDR first";; esac
D=$(awk "BEGIN{printf \"%.6f\", 1/$SLOW}")                 # source seconds used for the 1 s before the cover
awk "BEGIN{exit !($COVER>=$D-0.0005)}" || die "--cover must be at least $D s at --slow $SLOW"
awk "BEGIN{exit !($COVER<$LEN)}" || die "--cover is past the end of the video ($LEN s)"

SUB=4                                                      # sub-frames per output frame
MIX=$(awk "BEGIN{n=int($BLUR*$SUB+.5); print (n<1 ? 1 : n)}")
W=$(for _ in $(seq "$MIX"); do printf '1 '; done)
START=$(awk "BEGIN{s=$COVER-$D; printf \"%.6f\", (s<0 ? 0 : s)}")
# u = source time left before the cover; time left in the output = (u/D)^(1/1.4), so speed falls to 0 at the cover.
F="trim=start=$START:end=$(awk "BEGIN{printf \"%.6f\", $COVER+0.001}"),settb=1/90000"
F="$F,setpts='(1-pow(max($COVER-T,0)/$D,1/1.4))/TB',tpad=stop_mode=clone:stop_duration=1.5"
F="$F,minterpolate=fps=$((30*SUB)):mi_mode=mci:mc_mode=aobmc:me_mode=bidir:vsbmc=1:scd=none"
[ "$MIX" -gt 1 ] && F="$F,tmix=frames=$MIX:weights='${W% }'"
F="$F,fps=30:round=near:start_time=0,trim=duration=2,scale=trunc(iw/2)*2:trunc(ih/2)*2,format=yuv420p"
# Write to a temporary name first, and drop source metadata: phone videos can carry a location.
TMP="$(dirname "$OUT")/.smooth-$$.${OUT##*.}"; trap 'rm -f "$TMP"' EXIT; trap 'exit 130' INT TERM
ffmpeg -v error -nostdin -i "$IN" -map 0:v:0 -an -map_metadata -1 -vf "$F" -c:v libx264 -crf 10 -preset fast "$TMP"
[ "$(ffprobe -v error -select_streams v:0 -count_packets -show_entries stream=nb_read_packets -of csv=p=0 "$TMP" | tr -dc 0-9)" -ge 40 ] 2>/dev/null || die "no usable frames around --cover $COVER"
mv "$TMP" "$OUT"
echo "$OUT  cover at 1.00 s"
