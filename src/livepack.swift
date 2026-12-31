// livepack: wrap a video as a Live Photo that iOS can accept as a moving Lock Screen wallpaper.
// Output: HEVC 30 fps MOV + HEIC + .pvt bundle (AirDrop the .pvt and it arrives as one Live Photo).
// Writer setup and metadata layout adapted from x8hq/ios-live-photo-maker (MIT); see THIRD_PARTY_NOTICES.md.
import AVFoundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import VideoToolbox

struct maker_error: Error { let message: String; init(_ m: String) { message = m } }
func die(_ m: String) -> Never { FileHandle.standardError.write(Data(("livepack: " + m + "\n").utf8)); exit(2) }

let usage = """
usage: livepack VIDEO --cover SECONDS [--out DIR] [--name NAME] [--still IMAGE]

  --cover   moment in VIDEO where the wallpaper comes to rest (at least 0.5)
  --still   sharper image for the resting photo; must match the cover frame
"""
var input: String?, cover: Double?, outDir = ".", name = "wallpaper", stillPath: String?
var args = Array(CommandLine.arguments.dropFirst())
while !args.isEmpty {
    let a = args.removeFirst()
    func value() -> String { if args.isEmpty { die("\(a) needs a value") }; return args.removeFirst() }
    switch a {
    case "--cover": guard let v = Double(value()), v.isFinite else { die("--cover must be a number") }; cover = v
    case "--out": outDir = value()
    case "--name": name = value()
    case "--still": stillPath = value()
    case "-h", "--help": print(usage); exit(0)
    default: if a.hasPrefix("-") || input != nil { die("unexpected argument \(a)\n\(usage)") }; input = a
    }
}
guard let input, let cover else { die("missing arguments\n" + usage) }
guard !name.isEmpty, !name.contains("/"), !name.hasPrefix(".") else { die("--name must be a plain file name") }
guard cover >= 0.5 else { die("--cover must be at least 0.5 s: iOS needs motion before it") }

let fps: Int32 = 30
let bundle = URL(fileURLWithPath: outDir).appendingPathComponent(name + ".pvt")
// Build under a temporary name, so a failed or interrupted run never leaves a half-written bundle behind.
let work = URL(fileURLWithPath: outDir).appendingPathComponent(".livepack-" + UUID().uuidString)
let movURL = work.appendingPathComponent(name + ".MOV"), heicURL = work.appendingPathComponent(name + ".HEIC")
let id = UUID().uuidString

func pack() async throws {
    guard FileManager.default.isReadableFile(atPath: input) else { throw maker_error("cannot read \(input)") }
    let asset = AVURLAsset(url: URL(fileURLWithPath: input))
    guard let track = try? await asset.loadTracks(withMediaType: .video).first else { throw maker_error("\(input) has no video that macOS can open") }
    let length = try await track.load(.timeRange).end.seconds
    guard cover < length else { throw maker_error("--cover \(cover) is past the end (\(length) s)") }

    // Up to 1 s before the cover and 1 s after it, resampled to a constant 30 fps.
    let before = min(Int((cover * Double(fps)).rounded(.down)), Int(fps)), after = Int(fps)
    let start = cover - Double(before) / Double(fps), end = min(length, cover + Double(after) / Double(fps))
    let comp = try await AVMutableVideoComposition.videoComposition(withPropertiesOf: asset)
    comp.frameDuration = CMTime(value: 1, timescale: fps)
    comp.sourceTrackIDForFrameTiming = kCMPersistentTrackID_Invalid      // otherwise the source frame rate wins
    comp.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
    comp.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
    comp.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
    let size = CGSize(width: (comp.renderSize.width / 2).rounded(.down) * 2, height: (comp.renderSize.height / 2).rounded(.down) * 2)
    comp.renderSize = size
    if max(size.width, size.height) > 1920 { FileHandle.standardError.write(Data("livepack: warning: long side is over 1920 px; iOS may refuse the motion\n".utf8)) }

    guard !FileManager.default.fileExists(atPath: bundle.path) else { throw maker_error("\(bundle.path) already exists") }
    try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)

    let writer = try AVAssetWriter(outputURL: movURL, fileType: .mov)
    let tag = AVMutableMetadataItem()
    tag.identifier = .quickTimeMetadataContentIdentifier
    tag.dataType = kCMMetadataBaseDataType_UTF8 as String
    tag.value = id as NSString
    writer.metadata = [tag]
    let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
        AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                                    AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                                    AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
        AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 14_000_000, AVVideoAllowFrameReorderingKey: false,
                                          AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main_AutoLevel as String,
                                          AVVideoExpectedSourceFrameRateKey: fps]])
    let infoFormat = try live_metadata._00200_info_format(), stillFormat = try live_metadata._00201_still_format()
    let info = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: infoFormat)
    let mark = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: stillFormat)
    let pixels = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: nil)
    for i in [video, info, mark] { writer.add(i) }
    guard writer.startWriting() else { throw writer.error ?? maker_error("cannot start writing") }
    writer.startSession(atSourceTime: .zero)
    guard mark.append(try live_metadata._00211_still_sample(stillFormat, at: CMTime(value: Int64(before) * 20, timescale: 600))) else { throw maker_error("cannot write the cover marker") }
    mark.markAsFinished()

    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderVideoCompositionOutput(videoTracks: [track], videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
    output.videoComposition = comp
    reader.add(output)
    reader.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 90000), end: CMTime(seconds: end, preferredTimescale: 90000))
    guard reader.startReading() else { throw reader.error ?? maker_error("cannot read the video") }

    var n = 0, last: CVPixelBuffer?, coverFrame: CVPixelBuffer?
    func put(_ b: CVPixelBuffer) throws {
        while !video.isReadyForMoreMediaData || !info.isReadyForMoreMediaData {
            if writer.status == .failed { throw writer.error ?? maker_error("writer failed") }
            usleep(1000)
        }
        let t = CMTime(value: Int64(n), timescale: fps)
        guard pixels.append(b, withPresentationTime: t),
              info.append(try live_metadata._00210_info_sample(infoFormat, at: t, lasting: CMTime(value: 1, timescale: fps)))
        else { throw writer.error ?? maker_error("cannot write frame \(n)") }
        if n == before { coverFrame = b }
        last = b; n += 1
    }
    // The reader may skip output times with no new source frame, so place each frame by its timestamp.
    while n < before + after, let s = output.copyNextSampleBuffer() {
        guard let b = CMSampleBufferGetImageBuffer(s) else { continue }
        let slot = min(Int(((CMSampleBufferGetPresentationTimeStamp(s).seconds - start) * Double(fps)).rounded()), before + after)
        while n < slot { try put(last ?? b) }
        if n == slot, n < before + after { try put(b) }
    }
    if reader.status == .failed { throw reader.error ?? maker_error("reading failed") }
    reader.cancelReading()
    guard let hold = last else { throw maker_error("the video gave no frames") }
    while n < before + after { try put(hold) }          // video ends at the cover: hold the last frame
    video.markAsFinished(); info.markAsFinished()
    await writer.finishWriting()
    guard writer.status == .completed, let coverFrame else { throw writer.error ?? maker_error("cannot finish the movie") }

    let still: CGImage
    if let stillPath {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: stillPath) as CFURL, nil), let i = CGImageSourceCreateImageAtIndex(src, 0, nil) else { throw maker_error("cannot read \(stillPath)") }
        let a = Double(i.width) / Double(i.height), b = size.width / size.height
        if abs(a - b) / b > 0.01 { throw maker_error("--still has a different shape from the video") }
        still = i
    } else {
        // Keep the video's exact pixel values and tag them BT.709. Converting between Apple's "HDTV" video
        // profile and the BT.709 image profile shifts brightness by about 12% and trips the brightness gate.
        let ci = CIImage(cvPixelBuffer: coverFrame, options: [.colorSpace: NSNull()])
        let plain = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])
        guard let raw = plain.createCGImage(ci, from: ci.extent, format: .RGBA8, colorSpace: nil),
              let i = raw.copy(colorSpace: CGColorSpace(name: CGColorSpace.itur_709)!) else { throw maker_error("cannot render the still") }
        still = i
    }
    guard let dst = CGImageDestinationCreateWithURL(heicURL as CFURL, UTType.heic.identifier as CFString, 1, nil) else { throw maker_error("cannot create the HEIC") }
    CGImageDestinationAddImage(dst, still, [kCGImagePropertyMakerAppleDictionary: ["17": id], kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
    guard CGImageDestinationFinalize(dst) else { throw maker_error("cannot write the HEIC") }
    let plist = try PropertyListSerialization.data(fromPropertyList: ["PFVideoComplementMetadataVersionKey": "1"], format: .xml, options: 0)
    try plist.write(to: work.appendingPathComponent("metadata.plist"))
    try FileManager.default.moveItem(at: work, to: bundle)
    print("\(bundle.path)  \(Int(size.width))x\(Int(size.height)) \(fps) fps, cover at \(String(format: "%.2f", Double(before) / Double(fps))) s")
}
for sig in [SIGINT, SIGTERM] { signal(sig) { _ in try? FileManager.default.removeItem(at: work); _exit(130) } }
do { try await pack() } catch {
    try? FileManager.default.removeItem(at: work)
    die((error as? maker_error)?.message ?? error.localizedDescription)
}
