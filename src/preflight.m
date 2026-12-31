// preflight: explain why a Live Photo may refuse to move, or look choppy, as an iOS Lock Screen wallpaper.
//
// The interpolation check loads a PRIVATE macOS framework (FRC). It is for local diagnosis only:
// never ship it in an app. Without the framework that check is skipped.
#import <AVFoundation/AVFoundation.h>
#import <CoreImage/CoreImage.h>
#import <ImageIO/ImageIO.h>
#import <dlfcn.h>
#import <fcntl.h>
#import <sys/file.h>
#import <unistd.h>

@interface NSObject (PrivateFRC)
- (void)setQualityMode:(long)q; - (void)setUseCase:(unsigned long)u; - (void)setGatingLevel:(long)g;
- (void)setPreferredTransform:(CGAffineTransform)t; - (long)startSessionWithUsage:(long)u; - (long)endSession; - (BOOL)gated;
- (id)initWithBuffer:(CVPixelBufferRef)b presentationTimeStamp:(CMTime)t;
- (NSArray *)interpolateBetweenFirstFrame:(id)a secondFrame:(id)b timeScales:(NSArray *)s withError:(NSError **)e;
+ (long)getUsageFromSizeWidth:(unsigned long)w height:(unsigned long)h;
@end

enum { WINDOW = 13 };                      // frames before the cover that iOS plays (iOS 18.2)
static const double BRIGHT_WARN = 0.08, BRIGHT_FAIL = 0.10;
static const double MOVE_WARN = 0.010;     // share of screen height per frame; calibrated by eye, see docs/findings.md
static const OSType PF = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange;
static int fails, warns;
static BOOL partial;                        // the interpolation check did not run
static BOOL hung;                           // the private framework stopped answering: do not call it again

static void line(const char *tag, NSString *what, NSString *detail) {
    if (!strcmp(tag, "FAIL")) fails++; if (!strcmp(tag, "WARN")) warns++;
    printf("  %-5s %-14s %s\n", tag, what.UTF8String, detail.UTF8String);
}
static NSString *find(NSString *dir, NSArray *exts) {
    for (NSString *f in [[NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil] sortedArrayUsingSelector:@selector(compare:)])
        if (![f hasPrefix:@"."] && [exts containsObject:f.pathExtension.lowercaseString]) return [dir stringByAppendingPathComponent:f];
    return nil;
}
static NSString *stillID(NSString *path) {
    CGImageSourceRef s = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], NULL); if (!s) return nil;
    NSDictionary *p = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(s, 0, NULL)); CFRelease(s);
    return p[(id)kCGImagePropertyMakerAppleDictionary][@"17"];
}
static double luma(CVPixelBufferRef b) {   // mean of the Y plane, 0..1
    CVPixelBufferLockBaseAddress(b, kCVPixelBufferLock_ReadOnly);
    size_t w = CVPixelBufferGetWidthOfPlane(b, 0), h = CVPixelBufferGetHeightOfPlane(b, 0), r = CVPixelBufferGetBytesPerRowOfPlane(b, 0);
    const uint8_t *p = CVPixelBufferGetBaseAddressOfPlane(b, 0); double sum = 0;
    for (size_t y = 0; y < h; y += 2) for (size_t x = 0; x < w; x += 2) sum += p[y * r + x];
    CVPixelBufferUnlockBaseAddress(b, kCVPixelBufferLock_ReadOnly);
    return fmax(0, (sum / (((h + 1) / 2) * ((w + 1) / 2)) - 16) / 219);
}
// Movement by block matching on luma scaled to 480 rows (1 px = 0.21% of the height). Vision's optical flow was
// tried first, but it reported 9 px for a real 40 px move. Returns the fastest move that
// at least three blocks agree on. Whole pixels only, so expect an error of about 0.2% of the height.
enum { ROWS = 480, BLOCK = 16, REACH = 36 };
static uint8_t *small(CVPixelBufferRef b, int *W) {
    CVPixelBufferLockBaseAddress(b, kCVPixelBufferLock_ReadOnly);
    int w = (int)CVPixelBufferGetWidthOfPlane(b, 0), h = (int)CVPixelBufferGetHeightOfPlane(b, 0); size_t r = CVPixelBufferGetBytesPerRowOfPlane(b, 0);
    const uint8_t *p = CVPixelBufferGetBaseAddressOfPlane(b, 0); int sw = MAX(1, (int)lround((double)w * ROWS / h)); uint8_t *o = malloc(sw * ROWS);
    for (int y = 0; y < ROWS; y++) for (int x = 0; x < sw; x++) {
        int y0 = y * h / ROWS, y1 = MAX(y0 + 1, (y + 1) * h / ROWS), x0 = (int)((long)x * w / sw), x1 = MAX(x0 + 1, (int)((long)(x + 1) * w / sw)); unsigned t = 0;
        for (int j = y0; j < y1 && j < h; j++) for (int i = x0; i < x1 && i < w; i++) t += p[j * r + i];
        o[y * sw + x] = t / ((y1 - y0) * (x1 - x0)); }
    CVPixelBufferUnlockBaseAddress(b, kCVPixelBufferLock_ReadOnly); *W = sw; return o;
}
static int sad(const uint8_t *a, const uint8_t *b, int w) {      // block means removed, so changing light is not movement
    int ma = 0, mb = 0, t = 0;
    for (int y = 0; y < BLOCK; y++) for (int x = 0; x < BLOCK; x++) { ma += a[y * w + x]; mb += b[y * w + x]; }
    int d = (int)lround((double)(ma - mb) / (BLOCK * BLOCK));
    for (int y = 0; y < BLOCK; y++) for (int x = 0; x < BLOCK; x++) t += abs(a[y * w + x] - b[y * w + x] - d);
    return t;
}
static double motion(CVPixelBufferRef a, CVPixelBufferRef b) {
    int w, w2; uint8_t *p = small(a, &w), *q = small(b, &w2);
    if (w != w2) { free(p); free(q); return 0; } int n = 0, (*v)[2] = malloc(sizeof(int[2]) * (ROWS / BLOCK) * (w / BLOCK + 1));
    for (int y = 0; y + BLOCK <= ROWS; y += BLOCK) for (int x = 0; x + BLOCK <= w; x += BLOCK) {
        const uint8_t *s = p + y * w + x; int still = sad(s, q + y * w + x, w), best = still, bx = 0, by = 0;
        if (still < 3 * BLOCK * BLOCK) continue;                         // nothing visibly changed here
        for (int dy = -REACH; dy <= REACH; dy++) for (int dx = -REACH; dx <= REACH; dx++) {
            if (y + dy < 0 || y + dy + BLOCK > ROWS || x + dx < 0 || x + dx + BLOCK > w) continue;
            int c = sad(s, q + (y + dy) * w + x + dx, w) + 2 * (abs(dx) + abs(dy));   // prefer short moves on ties
            if (c < best) { best = c; bx = dx; by = dy; } }
        if (best > still / 2) continue;                                  // no convincing match: a fade, not a move
        v[n][0] = bx; v[n++][1] = by; }
    double top = 0;
    for (int i = 0; i < n; i++) { int agree = 0; for (int j = 0; j < n; j++) agree += hypot(v[i][0] - v[j][0], v[i][1] - v[j][1]) <= 1.5;
        if (agree >= 3) top = fmax(top, hypot(v[i][0], v[i][1]) / ROWS); }
    free(p); free(q); free(v); return top;
}
// Feed the same frame pairs to the macOS interpolator with the same name as the one iOS uses, quality gate on.
static NSString *interpolate(NSArray *frames, NSArray *times, size_t W, size_t H, BOOL verbose, BOOL *ran, BOOL *ok) {
    *ran = NO;
    if (hung) return @"skipped after an earlier timeout";
    if (getenv("PREFLIGHT_NO_PRIVATE") || !dlopen("/System/Library/PrivateFrameworks/FRC.framework/FRC", RTLD_NOW)) return @"not available here";
    Class FI = NSClassFromString(@"FRCFrameInterpolator"), F = NSClassFromString(@"FRCFrame");
    for (NSString *s in @[@"setQualityMode:", @"setUseCase:", @"setGatingLevel:", @"setPreferredTransform:", @"startSessionWithUsage:", @"endSession", @"gated", @"interpolateBetweenFirstFrame:secondFrame:timeScales:withError:"])
        if (![FI instancesRespondToSelector:NSSelectorFromString(s)]) return @"private API changed on this macOS";
    if (![FI respondsToSelector:@selector(getUsageFromSizeWidth:height:)] || ![F instancesRespondToSelector:@selector(initWithBuffer:presentationTimeStamp:)]) return @"private API changed on this macOS";
    // Several of these sessions at once can deadlock inside the framework, so take turns across processes.
    int turn = open([NSTemporaryDirectory() stringByAppendingPathComponent:@"livephoto-preflight.lock"].fileSystemRepresentation, O_CREAT | O_RDWR | O_CLOEXEC, 0600);
    if (turn >= 0) flock(turn, LOCK_EX);
    // The framework is chatty; capture its log so we can report the reason it gives.
    NSString *log = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    fflush(stdout); int o1 = dup(1), o2 = dup(2), fd = open(log.fileSystemRepresentation, O_CREAT | O_RDWR | O_TRUNC, 0600);
    dup2(fd, 1); dup2(fd, 2);
    __block BOOL good = YES, started = NO; dispatch_semaphore_t done = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ @autoreleasepool {
        id fi = [FI new]; [fi setQualityMode:0]; [fi setUseCase:1]; [fi setGatingLevel:0]; [fi setPreferredTransform:CGAffineTransformIdentity];
        started = [fi startSessionWithUsage:[FI getUsageFromSizeWidth:W height:H]] == -22000;
        NSMutableArray *w = [NSMutableArray new];
        for (NSUInteger i = 0; i < frames.count; i++) [w addObject:[[F alloc] initWithBuffer:(__bridge CVPixelBufferRef)frames[i] presentationTimeStamp:[times[i] CMTimeValue]]];
        for (NSUInteger i = 0; started && good && i + 1 < w.count; i++) {
            int m = i < 5 ? 1 : i < 9 ? 2 : i < 12 ? 3 : 4;      // our approximation of Apple's slow-down curve
            NSMutableArray *ts = [NSMutableArray new]; for (int j = 1; j <= m; j++) [ts addObject:@((float)j / (m + 1))];
            NSError *e = nil; good = [[fi interpolateBetweenFirstFrame:w[i] secondFrame:w[i + 1] timeScales:ts withError:&e] count] == (NSUInteger)m;
        }
        if (started) { [fi endSession]; good = good && ![fi gated]; }
    } dispatch_semaphore_signal(done); });
    BOOL stuck = dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 45 * NSEC_PER_SEC)) != 0;
    fflush(stdout); fflush(stderr); dup2(o1, 1); dup2(o2, 2); close(o1); close(o2); close(fd);
    NSString *text = [[NSString alloc] initWithData:[NSData dataWithContentsOfFile:log] encoding:NSUTF8StringEncoding] ?: @""; unlink(log.fileSystemRepresentation); if (turn >= 0) close(turn);
    if (verbose) printf("%s", text.UTF8String);
    if (stuck) { hung = YES; return @"timed out inside the private framework"; }
    if (!started) return @"interpolator would not start";
    *ran = YES; *ok = good; if (good) return @"accepted all 13 frame pairs";
    NSMutableOrderedSet *why = [NSMutableOrderedSet new];
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"gated \\(([^)]*)\\)" options:0 error:nil];
    for (NSTextCheckingResult *m in [re matchesInString:text options:0 range:NSMakeRange(0, text.length)]) [why addObject:[text substringWithRange:[m rangeAtIndex:1]]];
    return [NSString stringWithFormat:@"refused; reason: %@", why.count ? [why.array componentsJoinedByString:@", "] : @"not given"];
}

static BOOL check(NSString *mov, NSString *still, BOOL verbose) {
    AVURLAsset *as = [AVURLAsset assetWithURL:[NSURL fileURLWithPath:mov]];
    AVAssetTrack *v = [as tracksWithMediaType:AVMediaTypeVideo].firstObject;
    if (!v) { line("FAIL", @"video", @"no readable video track"); return NO; }
    // --- format
    NSString *mid = nil; for (AVMetadataItem *i in as.metadata) if ([i.identifier isEqual:AVMetadataIdentifierQuickTimeMetadataContentIdentifier]) mid = i.stringValue;
    NSString *sid = stillID(still);
    line(mid && [mid isEqual:sid] ? "ok" : "FAIL", @"pairing", mid && [mid isEqual:sid] ? @"photo and video share one identifier" : @"photo and video identifiers are missing or different");
    double key = -1; BOOL info = NO;
    for (AVAssetTrack *t in [as tracksWithMediaType:AVMediaTypeMetadata]) {
        if (!t.formatDescriptions.count) continue;
        NSString *ids = [(__bridge NSArray *)CMMetadataFormatDescriptionGetIdentifiers((__bridge CMFormatDescriptionRef)t.formatDescriptions[0]) componentsJoinedByString:@" "];
        if ([ids containsString:@"live-photo-info"]) info = YES;
        if ([ids containsString:@"still-image-time"]) for (AVAssetTrackSegment *g in t.segments) if (!g.empty) key = CMTimeGetSeconds(g.timeMapping.target.start);
    }
    line(info ? "ok" : "WARN", @"motion track", info ? @"live-photo-info is present" : @"no live-photo-info track; iOS often refuses such files");
    CMFormatDescriptionRef fd = (__bridge CMFormatDescriptionRef)v.formatDescriptions[0]; BOOL hevc = CMFormatDescriptionGetMediaSubType(fd) == 'hvc1';
    line(hevc ? "ok" : "WARN", @"codec", hevc ? @"HEVC (hvc1)" : @"not HEVC (hvc1); reports on other codecs conflict");
    CGRect box = CGRectApplyAffineTransform((CGRect){CGPointZero, v.naturalSize}, v.preferredTransform);
    CGSize sz = CGSizeMake(fabs(box.size.width), fabs(box.size.height)); double side = fmax(sz.width, sz.height);
    line(side <= 1920 ? "ok" : "WARN", @"video size", [NSString stringWithFormat:@"%.0fx%.0f%@", sz.width, sz.height, side <= 1920 ? @"" : @"; over 1920 px on the long side, iOS may refuse it"]);
    line("info", @"frame rate", [NSString stringWithFormat:@"%.2f fps%@", v.nominalFrameRate, v.nominalFrameRate > 45 ? @"; playback is ~30 fps anyway, and 13 frames now cover less time" : @""]);
    if (key < 0) { line("FAIL", @"cover", @"no still-image-time marker"); return NO; }
    // --- frames iOS will play
    AVAssetReader *r = [AVAssetReader assetReaderWithAsset:as error:nil];
    NSDictionary *want = @{(id)kCVPixelBufferPixelFormatTypeKey: @(PF), (id)kCVPixelBufferIOSurfacePropertiesKey: @{}, (id)kCVPixelBufferMetalCompatibilityKey: @YES};
    NSString *tf = (__bridge NSString *)CMFormatDescriptionGetExtension(fd, kCMFormatDescriptionExtension_TransferFunction);
    BOOL hdr = [tf isEqual:(__bridge id)kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG] || [tf isEqual:(__bridge id)kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ];
    if (hdr) line("WARN", @"colour", @"HDR video; brightness is checked on an SDR version. livepack writes SDR");
    CMVideoDimensions coded = CMVideoFormatDescriptionGetDimensions(fd);
    AVAssetReaderOutput *o;
    if (hdr || !CGAffineTransformIsIdentity(v.preferredTransform) || coded.width != v.naturalSize.width || coded.height != v.naturalSize.height) {
        // Rotated, HDR or non-square pixels: let AVFoundation produce the picture as displayed.
        AVMutableVideoComposition *vc = [AVMutableVideoComposition videoCompositionWithPropertiesOfAsset:as];
        vc.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2; vc.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2; vc.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2;
        AVAssetReaderVideoCompositionOutput *co = [AVAssetReaderVideoCompositionOutput assetReaderVideoCompositionOutputWithVideoTracks:@[v] videoSettings:want];
        co.videoComposition = vc; o = co;
    } else o = [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:v outputSettings:want];
    [r addOutput:o]; [r startReading];
    NSMutableArray *fr = [NSMutableArray new], *tm = [NSMutableArray new]; CMSampleBufferRef s; NSUInteger seen = 0;
    while ((s = [o copyNextSampleBuffer])) { @autoreleasepool {
        CVPixelBufferRef b = CMSampleBufferGetImageBuffer(s); CMTime t = CMSampleBufferGetPresentationTimeStamp(s);
        if (b && CMTimeGetSeconds(t) < key - 2.0 / 600) { seen++; [fr addObject:(__bridge id)b]; [tm addObject:[NSValue valueWithCMTime:t]]; if (fr.count > WINDOW) { [fr removeObjectAtIndex:0]; [tm removeObjectAtIndex:0]; } }
        CFRelease(s); } }
    if (r.status == AVAssetReaderStatusFailed) { line("FAIL", @"video", r.error.localizedDescription); return NO; }
    NSString *cd = [NSString stringWithFormat:@"at %.2f s, %lu frames before it", key, (unsigned long)seen];
    if (seen <= WINDOW) { line("FAIL", @"cover", [cd stringByAppendingString:@"; more than 13 are needed"]); return NO; }
    line(key >= .5 - .002 ? "ok" : "WARN", @"cover", key >= .5 - .002 ? cd : [cd stringByAppendingString:@"; other tools advise 0.5 s or later"]);
    // The photo is the last "frame" of the effect.
    size_t W = CVPixelBufferGetWidth((__bridge CVPixelBufferRef)fr.lastObject), H = CVPixelBufferGetHeight((__bridge CVPixelBufferRef)fr.lastObject); CIImage *im = [CIImage imageWithContentsOfURL:[NSURL fileURLWithPath:still] options:@{kCIImageApplyOrientationProperty: @YES}];
    if (!im) { line("FAIL", @"photo", @"cannot be read"); return NO; }
    im = [im imageByApplyingTransform:CGAffineTransformMakeScale(W / im.extent.size.width, H / im.extent.size.height)];
    // How iOS converts the photo to the video's colours is not known. Two reasonable ways differ by about 12% in
    // brightness, so try both and keep the closer one: this avoids false alarms, at the cost of missing small jumps.
    CVPixelBufferRef lastFrame = (__bridge CVPixelBufferRef)fr.lastObject, sb = NULL; double target = luma(lastFrame);
    for (int k = 0; k < 2; k++) {
        CGColorSpaceRef cs = CGColorSpaceCreateWithName(k ? kCGColorSpaceCoreMedia709 : kCGColorSpaceITUR_709);
        CVPixelBufferRef t = NULL; CVPixelBufferCreate(NULL, W, H, PF, (__bridge CFDictionaryRef)@{(id)kCVPixelBufferIOSurfacePropertiesKey: @{}, (id)kCVPixelBufferMetalCompatibilityKey: @YES}, &t);
        if (!t) { CGColorSpaceRelease(cs); line("FAIL", @"photo", @"cannot be converted"); return NO; }
        CVBufferPropagateAttachments(lastFrame, t);
        [[CIContext context] render:im toCVPixelBuffer:t bounds:CGRectMake(0, 0, W, H) colorSpace:cs]; CGColorSpaceRelease(cs);
        if (!sb || fabs(luma(t) - target) < fabs(luma(sb) - target)) { if (sb) CVPixelBufferRelease(sb); sb = t; } else CVPixelBufferRelease(t);
    }
    [fr addObject:CFBridgingRelease(sb)]; [tm addObject:[NSValue valueWithCMTime:CMTimeMakeWithSeconds(key, 600)]];
    // --- brightness and movement
    double worst = 0, drop = 0, move = 0; int wi = 0, di = 0, mi = 0;
    for (int i = 0; i < WINDOW; i++) { @autoreleasepool {
        CVPixelBufferRef a = (__bridge CVPixelBufferRef)fr[i], b = (__bridge CVPixelBufferRef)fr[i + 1];
        double p = luma(a), q = luma(b), c = (q - p) / fmax(p, .004), m = motion(a, b);
        if (c > worst) { worst = c; wi = i; } if (-c > drop) { drop = -c; di = i; } if (m > move) { move = m; mi = i; }
        if (verbose) printf("        pair %2d  brightness %+6.1f%%  movement %.2f%%\n", i + 1, (q - p) / fmax(p, .004) * 100, m * 100); } }
    line(worst >= BRIGHT_FAIL ? "FAIL" : worst > BRIGHT_WARN ? "WARN" : "ok", @"brightness", [NSString stringWithFormat:@"largest rise %.1f%% per frame (pair %d); keep it under 8%%", worst * 100, wi + 1]);
    // The interpolator only refuses rises. Sudden darkening passes on a Mac but has not been tried on a phone.
    if (drop > BRIGHT_FAIL) line("WARN", @"darkening", [NSString stringWithFormat:@"drops %.1f%% in one frame (pair %d); accepted on a Mac, untested on a phone", drop * 100, di + 1]);
    line(move > MOVE_WARN ? "WARN" : "ok", @"smoothness", [NSString stringWithFormat:@"fastest part moves %.2f%% of the height per frame (pair %d)%@", move * 100, mi + 1, move > MOVE_WARN ? @"; likely to look choppy" : @""]);
    BOOL ran, ok = NO; NSString *d = interpolate(fr, tm, W, H, verbose, &ran, &ok);
    partial = !ran;
    line(!ran ? "skip" : ok ? "ok" : "FAIL", @"interpolation", d);
    return YES;
}

int main(int c, char **v) { @autoreleasepool {
    NSMutableArray *in = [NSMutableArray new]; BOOL verbose = NO;
    for (int i = 1; i < c; i++) { if (!strcmp(v[i], "-v")) verbose = YES; else if (v[i][0] == '-') { in = nil; break; } else [in addObject:@(v[i])]; }
    if (!in.count) { fprintf(stderr, "usage: preflight [-v] BUNDLE.pvt|FOLDER ...\n       preflight [-v] VIDEO.mov PHOTO.heic\n"); return 2; }
    NSArray *V = @[@"mov"], *P = @[@"heic", @"jpg", @"jpeg"]; NSMutableArray *jobs = [NSMutableArray new]; NSFileManager *fm = NSFileManager.defaultManager; BOOL dir;
    if (in.count == 2 && [V containsObject:[in[0] pathExtension].lowercaseString] && [P containsObject:[in[1] pathExtension].lowercaseString]) [jobs addObject:@[in[0], in[0], in[1]]];
    else for (NSString *p in in) {
        NSString *m = nil, *s = nil; if ([fm fileExistsAtPath:p isDirectory:&dir] && dir) { m = find(p, V); s = find(p, P); }
        if (!m || !s) { fprintf(stderr, "preflight: %s: no .mov + .heic/.jpg pair here\n", p.UTF8String); return 2; }
        [jobs addObject:@[p, m, s]]; }
    int bad = 0;
    for (NSArray *j in jobs) { @autoreleasepool {
        for (int k = 1; k < 3; k++) if (![fm isReadableFileAtPath:j[k]]) { fprintf(stderr, "preflight: cannot read %s\n", [j[k] UTF8String]); return 2; }
        // File name only: people post this output, and a full path can contain their name.
        fails = warns = 0; partial = NO; printf("%s\n", [j[0] lastPathComponent].UTF8String); if (!check(j[1], j[2], verbose) && !fails) fails = 1;
        printf("  => %s\n\n", fails ? "LIKELY REFUSED" : warns ? "MAY WORK, see WARN" : partial ? "NO PROBLEM FOUND, but the interpolation check did not run" : "LOOKS GOOD (still test on a real iPhone)"); bad |= fails > 0; } }
    fflush(stdout); if (hung) _exit(bad);       // a stuck worker thread must not block the exit
    return bad;
} }
