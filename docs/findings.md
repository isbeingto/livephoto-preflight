# Findings

Each claim is marked by how we know it:

- **phone**: seen on one real iPhone; its exact model and iOS version were not recorded, so it may not have run iOS 18.2
- **Mac**: measured with the same-named private interpolator in macOS
- **code**: read in decompiled iOS 18.2 code, in `VCPSettlingEffectAnalyzer`
- **guess**: fits what we saw, but untested

## How the wake animation works

- It takes the 13 frames before the cover photo and ends on the photo. *(code)*
- It creates in-between frames with `FRCFrameInterpolator` and slows towards the end. *(code)*
- `preflight` approximates how many in-between frames are made at each step; the exact slow-down curve may differ.
- Output is about 30 fps; the frame interval is fixed at 0.0333 s. *(code)*
- A 60 fps version looked as choppy as the 30 fps one. *(phone)* With 60 fps, the 13 frames also cover only half as much time.

## Brightness

The interpolator has a quality gate that can refuse a frame pair with the reason "brightness".

| Average brightness rise between two frames | Result *(Mac)* |
|---|---|
| up to about 8% | accepted |
| about 10% and more | refused |

Only rises are refused. Drops of 20% to 26% in one frame were accepted. *(Mac)* We have not tried sudden darkening on a phone.

We did not test closely between 8% and 10%, so `preflight` warns there. The gate also appears to look at absolute change, so very dark or very bright clips may behave differently. *(guess)*

A night-to-day clip with large jumps showed "Motion not available". *(phone)* Making the change linear, starting from half-light and using 30 fps fixed it. *(phone)* We changed these together, so brightness is the most likely cause, not a proven one.

**Trick:** a thin, very bright object such as a lightning bolt barely moves the average. Keep the flash small and let the glow around it build slowly. *(Mac)*

## Smoothness

`preflight` measures how far the fastest part moves per frame, as a share of the picture height.

| Three test scenes | Fastest movement per frame |
|---|---|
| Versions with full movement; one was judged choppy *(phone)* | 1.3% to 1.9% |
| Versions with a third of the movement; one was judged clearly smoother *(phone)* | 0.7% to 0.9% |

The warning line is 1.0%, between the two groups. It rests on one person's judgement, so treat it as a hint. The measurement works in whole steps of about 0.2%. It can miss very small objects, repeating patterns, and moves over 7.5% of the height.

The smoother version also had softer edges, motion blur and an ease to a stop, so not all of the gain comes from moving less.

## Photo and video colours

The photo is the last frame of the effect, so it must match the video. Apple's frameworks have two "BT.709" profiles: one for video and one for images. Converting between them changed brightness by 12% to 14% in our tests. *(Mac)*

- `livepack` keeps the video's exact pixel values and labels the photo BT.709. An earlier renderer using this labelling worked on a phone. *(phone)*
- We do not know which conversion iOS uses. `preflight` tries both and keeps the closer one. That avoids false alarms, but it can miss a mismatch of this size.

## Format

- 720x1560 and 1080x1920 HEVC videos at 30 fps both worked, 2 s long with the cover at 1.0 s. *(phone)*
- Other projects report that the `live-photo-info` track is needed, that a long side over 1920 px fails, and that covers before 0.5 s fail. We follow this advice but did not test it. See [open-wallpaper-engine-mac PR 288](https://github.com/deepratna-awale/open-wallpaper-engine-mac/pull/288) and the [Glitter Live notices](https://github.com/BuddhaNag12/glitter-live/blob/HEAD/THIRD_PARTY_NOTICES.md), which preserve measurements from the LivePaper project (no longer online).
- Reports conflict: [live-photo-batch](https://github.com/pudding0503/live-photo-batch) needed 60 fps on its test device, while 30 fps worked on ours.

## Open questions

- Do iOS 26 and 27 still use 13 frames and 30 fps?
- Where exactly between 8% and 10% is the limit, and is it the same on the phone?
- Which photo colour conversion does iOS use?
