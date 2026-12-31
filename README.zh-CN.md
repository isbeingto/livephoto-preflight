# livephoto-preflight

[English](README.md)

**修复 iPhone 上卡顿的实况照片壁纸，并查清有些壁纸为什么完全不动。**

换成 60 帧没有用：锁屏只播放大约 13 帧，速度约为每秒 30 帧。真正有用的是让画面每帧移动得少一点。这套 macOS 工具可以测量并改善这一点，还能查出会让动态完全失效的亮度突变。

```text
$ build/preflight flash.pvt
  ok    pairing        photo and video share one identifier
  ok    motion track   live-photo-info is present
  ...
  FAIL  brightness     largest rise 36.3% per frame (pair 8); keep it under 8%
  FAIL  interpolation  refused; reason: brightness
  => LIKELY REFUSED
```

## 我们发现了什么

1. **只会播放很短的一段。** 在 iOS 18.2 里，点亮屏幕时用的是封面之前的 13 帧，并放慢播放。按 30 帧算，大约只有原视频的 0.43 秒。
2. **突然变亮会让动态失效。** 在 Mac 上检查时，每帧变亮 8% 左右能通过，10% 左右会被拒，突然变暗则能通过。有一张“黑夜变白天”的壁纸，在 iPhone 上提示「动态效果不可用」，把亮度变化放缓（同时改成 30 帧）后就能动了。
3. **60 帧不会更顺滑。** 播放时都是大约 30 帧，真正有影响的是每帧移动多远。
4. **每帧移动得越少，看起来越顺。** 逐渐减速停下、柔和的边缘和运动模糊也有帮助。

证据、数据和还没弄清的问题：[docs/findings.md](docs/findings.md)（英文）。

## 使用前请了解

- 真机结果只来自**一台 iPhone 和一个人的观感**，当时没有记录具体型号和系统版本。13 帧和 30 帧这两个数字来自反编译的 iOS 18.2 代码，其他系统版本可能不同。
- `LOOKS GOOD` 只是预测，不是保证，请务必在真机上测试。
- 插帧检查用到了 **macOS 的私有框架**，系统更新后可能失效，而且跳过检查不等于通过。绝不能把它放进要上架的 App。设置 `PREFLIGHT_NO_PRIVATE=1` 可以关掉它，其他检查照常运行。
- 本仓库不包含任何 Apple 代码。能否使用私有框架，请自行确认当地规定和相关条款。
- `smooth.sh` 处理的是成片。它救不了镜头硬切，动作太快或太复杂时可能出现拖影。

## 编译

需要 macOS 和 Xcode 命令行工具。`smooth.sh` 和测试还需要 `ffmpeg`。

```bash
make
```

## 使用

**1. 检查。** 可以传入 `.pvt`、只放了一组照片和视频的文件夹，或者直接传两个文件：

```bash
build/preflight IMG_1234.MOV IMG_1234.HEIC
```

从 Mac 的“照片”里导出这两个文件：选中实况照片，点“文件”→“导出”→“导出未修改的原片”。
加上 `-v` 可以看每一帧的数据。退出码：0 表示没有 `FAIL`，1 表示有 `FAIL`，2 表示用法或文件错误。

**2. 变顺滑。** `--cover` 是壁纸最后停住的那个时刻：

```bash
./smooth.sh IMG_1234.MOV smooth.mov --cover 1.5 --slow 2
```

`--slow` 越大，每帧移动越少，但能看到的动作也越少。

**3. 封装**成实况照片：

```bash
build/livepack smooth.mov --cover 1 --name my-wallpaper
```

再检查一次，然后把 `my-wallpaper.pvt` 隔空投送到 iPhone，在“照片”里设为壁纸。

## 查出问题后怎么办

| 结果 | 处理方法 |
|---|---|
| `pairing`、`motion track`、`codec` | 用 `livepack` 重新封装 |
| `video size` | 把长边缩小到 1920 像素以内，再重新封装 |
| `cover` | 把封面选晚一点，至少在第 0.5 秒 |
| `brightness` | 换一个没有闪光的时刻，或者在剪辑软件里把变化放缓。`smooth.sh` 只对渐变有帮助 |
| `darkening` | 在真机上试一下，如果不动，就把变暗的过程放缓 |
| `colour` | 这是 HDR 视频，用 `livepack` 重新封装，会输出 SDR |
| `smoothness` | 用 `smooth.sh` 并调大 `--slow`，或者换一段更平稳的画面 |
| `interpolation` | 先解决 `brightness`，仍然不行就换一个时刻 |

如果全部通过但壁纸还是不动，请确认“低电量模式”和“减弱动态效果”都已关闭。

## 欢迎帮忙

最有用的贡献，是其他 iPhone 型号和 iOS 版本的测试结果。请附上手机型号、系统版本、完整的 `preflight -v` 输出，以及壁纸有没有动。
请只分享你有权公开的照片和视频。原片可能带有定位信息，分享前请先去掉。

## 测试

```bash
make test
```

## 许可证

MIT，见 [LICENSE](LICENSE)。封装代码基于 [x8hq/ios-live-photo-maker](https://github.com/x8hq/ios-live-photo-maker)、Yuyang Zeng 的 LivePaper 和 Buddha Nag 的 [Glitter Live](https://github.com/BuddhaNag12/glitter-live)，均为 MIT 许可，见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
本项目与 Apple 无关。iPhone、iOS 和 Live Photos 是 Apple Inc. 的商标。
