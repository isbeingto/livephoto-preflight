# livephoto-preflight

[简体中文](README.zh-CN.md)

**Fix choppy Live Photo wallpapers on iPhone, and find out why some will not move at all.**

Switching to 60 fps does not help: the Lock Screen plays about 13 frames at roughly 30 fps. What helps is moving things less per frame. These macOS tools measure that, fix it, and catch the brightness jumps that can stop the motion completely.

```text
$ build/preflight flash.pvt
  ok    pairing        photo and video share one identifier
  ok    motion track   live-photo-info is present
  ...
  FAIL  brightness     largest rise 36.3% per frame (pair 8); keep it under 8%
  FAIL  interpolation  refused; reason: brightness
  => LIKELY REFUSED
```

## What we found

1. **Only a short moment plays.** In iOS 18.2, waking the phone uses the 13 frames before the cover photo, slowed down. At 30 fps that is about 0.43 s of your clip.
2. **Getting brighter too suddenly can block the motion.** A rise of around 8% per frame passed our Mac check and around 10% was refused. Sudden darkening was accepted. A night-to-day wallpaper that showed "Motion not available" on an iPhone started working after we smoothed its brightness (and moved to 30 fps).
3. **60 fps does not make it smoother.** Playback is about 30 fps either way. What matters is how far things move per frame.
4. **Less movement per frame looks smoother.** Easing to a stop, soft edges and motion blur also help.

Evidence, numbers and open questions: [docs/findings.md](docs/findings.md).

## Limits: please read

- Phone results come from **one iPhone and one person's eyes**. We did not record its exact model and iOS version. The 13-frame and 30 fps figures come from decompiled iOS 18.2 code. Other iOS versions may differ.
- `LOOKS GOOD` is a prediction, not a promise. Always test on a real iPhone.
- The interpolation check uses a **private macOS framework**. It may break with any macOS update, and a skipped check is not a pass. Never ship it in an app. Set `PREFLIGHT_NO_PRIVATE=1` to turn it off; the other checks still run.
- This repository contains no Apple code. Check for yourself whether using a private framework is allowed where you are.
- `smooth.sh` works on finished footage. It cannot rescue hard cuts, and fast or complex motion may smear.

## Build

Needs macOS with the Xcode command line tools. `smooth.sh` and the tests also need `ffmpeg`.

```bash
make
```

## Use

**1. Check** a `.pvt` bundle, a folder holding one photo and video pair, or the two files:

```bash
build/preflight IMG_1234.MOV IMG_1234.HEIC
```

To get both files from Photos on a Mac: select the Live Photo, then File > Export > Export Unmodified Original.
Add `-v` for frame-by-frame numbers. The exit code is 0 for no `FAIL`, 1 for a `FAIL`, 2 for a usage or file error.

**2. Smooth** a choppy one. `--cover` is the moment where the wallpaper comes to rest:

```bash
./smooth.sh IMG_1234.MOV smooth.mov --cover 1.5 --slow 2
```

A higher `--slow` moves less per frame, but shows less of the action.

**3. Pack** it as a Live Photo:

```bash
build/livepack smooth.mov --cover 1 --name my-wallpaper
```

Then check it again, AirDrop `my-wallpaper.pvt` to the iPhone, and set it as the wallpaper from Photos.

## What to do about each result

| Result | Try this |
|---|---|
| `pairing`, `motion track`, `codec` | Repack with `livepack` |
| `video size` | Scale the long side to 1920 px or less, then repack |
| `cover` | Pick a later cover, at least 0.5 s in |
| `brightness` | Pick a moment without a flash, or make the change slower in your editor. `smooth.sh` only helps with gradual changes |
| `darkening` | Test it on the phone; slow the change down if it does not move |
| `colour` | HDR video: repack with `livepack`, which writes SDR |
| `smoothness` | `smooth.sh` with a higher `--slow`, or a calmer moment |
| `interpolation` | Fix `brightness` first. If it still fails, try another moment |

If everything passes and the wallpaper still does not move, check that Low Power Mode and Reduce Motion are off.

## Help wanted

Reports from other iPhones and iOS versions are the most useful contribution. Please include the iPhone model, the iOS version, the full `preflight -v` output, and whether it moved.
Please only share photos and videos that you have the right to share. Originals can contain your location, so remove it first.

## Test

```bash
make test
```

## Licence

MIT, see [LICENSE](LICENSE). The packaging code builds on [x8hq/ios-live-photo-maker](https://github.com/x8hq/ios-live-photo-maker), LivePaper by Yuyang Zeng and [Glitter Live](https://github.com/BuddhaNag12/glitter-live) by Buddha Nag, all MIT: see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
Not affiliated with Apple. iPhone, iOS and Live Photos are trademarks of Apple Inc.
