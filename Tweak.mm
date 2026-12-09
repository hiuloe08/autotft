// AutoTFT iOS – dylib tiêm vào TFT (không cần Substrate: dùng method swizzling thuần runtime)
#ifdef __cplusplus
#import <opencv2/opencv.hpp>
#endif
#import <UIKit/UIKit.h>
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#import <Vision/Vision.h>
#import <WebKit/WebKit.h>
#import <objc/runtime.h>
#import <CommonCrypto/CommonHMAC.h>
#import <ImageIO/ImageIO.h>
#import "license_config.h"
#include <map>
#include <string>
#include <vector>

// OpenCV 4.10 iOS có kèm object Swift; định nghĩa sẵn các symbol này để linker không đòi thư viện swiftCompatibility
extern "C" {
int _swift_FORCE_LOAD_$_swiftCompatibility50 = 0;
int _swift_FORCE_LOAD_$_swiftCompatibility51 = 0;
int _swift_FORCE_LOAD_$_swiftCompatibilityDynamicReplacements = 0;
}

// ---------- private API ----------
@interface UITouch (P)
- (void)setWindow:(UIWindow *)w; - (void)setView:(UIView *)v; - (void)setTapCount:(NSUInteger)c;
- (void)_setLocationInWindow:(CGPoint)p resetPrevious:(BOOL)r;
- (void)setPhase:(UITouchPhase)p; - (void)setTimestamp:(NSTimeInterval)t;
- (void)_setIsFirstTouchForView:(BOOL)b;
@end
@interface UIEvent (P) - (void)_addTouch:(UITouch *)t forDelayedDelivery:(BOOL)b; - (void)_clearTouches; @end
@interface UIApplication (P) - (UIEvent *)_touchesEvent; @end

// ---------- cấu hình (Documents/AutoTFT/config.json) ----------
// Mọi toạ độ là tỉ lệ 0..1 của màn hình để không phụ thuộc độ phân giải.
static NSArray<NSValue *> *gSlots;      // 5 ô shop
static CGRect  gGoldROI;
static CGPoint gRerollPt;
static NSArray<NSString *> *gChamps;    // tên file template (không đuôi) cần mua
static double gThreshold = 0.65, gMargin = 0.04, gSleep = 0.05, gRerollCD = 0.35;
static int gMinGold = 56;
static BOOL gEconomy = NO;
// AI xoay thông minh: tự chọn mốc vàng giữ lại theo vòng, máu, cấp và ước lượng tỉ lệ thắng
static BOOL gAI = NO; static double gAIRisk = 0;                 // gAIRisk: -1 an toàn ... +1 liều
static CGRect gStageROI, gLevelROI, gHpROI;                      // vùng đọc vòng (3-2), cấp, máu (tỉ lệ 0..1)
static UILabel *gAILabel;
static NSMutableDictionary *gCfg;
static NSString *gSeason = @"19";
// Nhận diện nút làm mới: tìm ảnh nút (reroll_btn.png) trong vùng tìm kiếm, bấm đúng vị trí tìm thấy
static BOOL gRerollDetect = NO, gRerollHave = NO, gMatchName = YES;   // gMatchName: nhận diện tướng bằng cách đọc tên (OCR)
static CGRect gRerollROI, gRerollSearch;          // ROI để chụp ảnh nút; vùng tìm nút (tỉ lệ 0..1)
static CGPoint gRerollFound; static double gRerollNextFind = 0;

static NSString *dir(void) {
    NSString *d = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject stringByAppendingPathComponent:@"AutoTFT"];
    [[NSFileManager defaultManager] createDirectoryAtPath:[d stringByAppendingPathComponent:@"templates"] withIntermediateDirectories:YES attributes:nil error:nil];
    return d;
}
static NSString *CollDir(void) {
    NSString *d = [dir() stringByAppendingPathComponent:@"collected"];
    [[NSFileManager defaultManager] createDirectoryAtPath:d withIntermediateDirectories:YES attributes:nil error:nil];
    return d;
}
// ---------- key bản quyền (kiểm tra qua máy chủ, xem server/README.md) ----------
static BOOL gLicOK = NO; static long long gLicExp = 0;
static void LicShowLock(NSString *msg); static void LicHideLock(void);
static BOOL LicDev(void) { return [AT_LIC_SERVER containsString:@"example.workers.dev"]; }   // chưa cấu hình máy chủ: chạy không cần key
static NSString *LicHWID(void) { return UIDevice.currentDevice.identifierForVendor.UUIDString ?: @"unknown"; }
static NSString *LicHMAC(NSString *msg) {
    const char *k = AT_LIC_SECRET.UTF8String, *m = msg.UTF8String; unsigned char o[CC_SHA256_DIGEST_LENGTH];
    CCHmac(kCCHmacAlgSHA256, k, strlen(k), m, strlen(m), o);
    NSMutableString *h = [NSMutableString string]; for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [h appendFormat:@"%02x", o[i]]; return h;
}
static NSString *LicFile(void) { return [dir() stringByAppendingPathComponent:@"key.txt"]; }
static NSString *LicNorm(NSString *k) { return [[k stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] uppercaseString] ?: @""; }
static NSString *LicSaved(void) { return LicNorm([NSString stringWithContentsOfFile:LicFile() encoding:NSUTF8StringEncoding error:nil]); }
static NSString *LicExpText(void) {
    if (gLicExp <= 0) return @"HSD: vĩnh viễn";
    NSDateFormatter *f = [NSDateFormatter new]; f.dateFormat = @"dd/MM/yyyy HH:mm";
    return [@"HSD: " stringByAppendingString:[f stringFromDate:[NSDate dateWithTimeIntervalSince1970:gLicExp]]];
}
// done(ok, daTraLoi, thôngBáo): daTraLoi = NO nghĩa là lỗi mạng/chữ ký (không kết luận key sai)
static void LicVerify(NSString *key, void (^done)(BOOL ok, BOOL answered, NSString *msg)) {
    key = LicNorm(key);
    if (key.length < 6) { done(NO, YES, @"Key không hợp lệ"); return; }
    NSString *nonce = NSUUID.UUID.UUIDString, *hw = LicHWID();
    NSMutableURLRequest *rq = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[AT_LIC_SERVER stringByAppendingString:@"/verify"]] cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:15];
    rq.HTTPMethod = @"POST"; [rq setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    rq.HTTPBody = [NSJSONSerialization dataWithJSONObject:@{ @"key": key, @"hwid": hw, @"nonce": nonce } options:0 error:nil];
    [[NSURLSession.sharedSession dataTaskWithRequest:rq completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        dispatch_async(dispatch_get_main_queue(), ^{
            NSDictionary *j = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
            if (e || ![j isKindOfClass:NSDictionary.class]) { done(NO, NO, @"Không kết nối được máy chủ"); return; }
            BOOL ok = [j[@"ok"] boolValue]; long long exp = [j[@"exp"] longLongValue];
            NSString *want = LicHMAC([NSString stringWithFormat:@"%d|%lld|%@|%@|%@", ok ? 1 : 0, exp, key, hw, nonce]);
            if (![[[j[@"sig"] description] lowercaseString] isEqualToString:want]) { done(NO, NO, @"Phản hồi máy chủ không hợp lệ"); return; }
            if (ok && exp > 0 && exp < (long long)NSDate.date.timeIntervalSince1970) { done(NO, YES, @"Key đã hết hạn"); return; }
            if (ok) { gLicExp = exp; [key writeToFile:LicFile() atomically:YES encoding:NSUTF8StringEncoding error:nil]; }
            done(ok, YES, ok ? @"OK" : ([j[@"msg"] description] ?: @"Key không hợp lệ"));
        });
    }] resume];
}
static void LicStart(void) {
    if (LicDev()) { gLicOK = YES; return; }
    NSString *k = LicSaved();
    if (k.length) LicVerify(k, ^(BOOL ok, BOOL ans, NSString *m) { if (ok) { gLicOK = YES; LicHideLock(); } else LicShowLock(m); });
    [NSTimer scheduledTimerWithTimeInterval:600 repeats:YES block:^(NSTimer *t) {      // kiểm tra lại mỗi 10 phút
        NSString *kk = LicSaved(); if (!gLicOK || !kk.length) return;
        LicVerify(kk, ^(BOOL ok, BOOL ans, NSString *m) { if (!ok && ans) { gLicOK = NO; LicShowLock(m); } });   // mất mạng tạm thời thì giữ nguyên
    }];
}

// ---------- ảnh tướng nhúng sẵn trong dylib (templates/ lúc build) ----------
// Thứ tự ưu tiên: file trong Documents/AutoTFT/templates/ (ảnh người dùng tự lưu) -> ảnh nhúng sẵn.
extern "C" { extern const unsigned long AutoTFT_pack_size; extern const char AutoTFT_pack[]; }
struct EmbImg { const unsigned char *p; uint32_t n; };
static std::map<std::string, EmbImg> gEmb;
static void EmbInit(void) {
    static BOOL done = NO; if (done) return; done = YES;
    const unsigned char *b = (const unsigned char *)AutoTFT_pack; size_t sz = AutoTFT_pack_size, o = 0;
    if (sz < 4) return;
    uint32_t cnt; memcpy(&cnt, b, 4); o = 4;
    for (uint32_t i = 0; i < cnt; i++) {
        if (o + 2 > sz) break; uint16_t l; memcpy(&l, b + o, 2); o += 2;
        if (o + l + 4 > sz) break; std::string nm((const char *)b + o, l); o += l;
        uint32_t n; memcpy(&n, b + o, 4); o += 4;
        if (o + n > sz) break; gEmb[nm] = { b + o, n }; o += n;
    }
}
static BOOL EmbHas(NSString *n) { EmbInit(); return gEmb.count(n.UTF8String) > 0; }
static NSString *TplFile(NSString *n) { return [[dir() stringByAppendingPathComponent:@"templates"] stringByAppendingPathComponent:[n stringByAppendingString:@".png"]]; }
static cv::Mat EmbMat(NSString *n) {
    EmbInit(); auto it = gEmb.find(n.UTF8String); if (it == gEmb.end()) return cv::Mat();
    return cv::imdecode(cv::Mat(1, (int)it->second.n, CV_8UC1, (void *)it->second.p), cv::IMREAD_COLOR);
}
// Ảnh hiển thị trong menu: giải mã thu nhỏ bằng ImageIO rồi cache (không đọc/giải mã PNG đầy đủ mỗi lần dựng lại menu)
static NSMutableDictionary<NSString *, UIImage *> *gImgCache; static NSMutableDictionary<NSString *, NSNumber *> *gHasCache;
static void TplCacheDrop(NSString *n) { [gImgCache removeObjectForKey:n]; [gHasCache removeObjectForKey:n]; }
static void TplCacheClear(void) { [gImgCache removeAllObjects]; [gHasCache removeAllObjects]; }
static UIImage *TplImage(NSString *n) {
    if (!gImgCache) gImgCache = [NSMutableDictionary new];
    UIImage *hit = gImgCache[n]; if (hit) return hit;
    NSData *d = [NSData dataWithContentsOfFile:TplFile(n)];
    if (!d) { EmbInit(); auto it = gEmb.find(n.UTF8String); if (it == gEmb.end()) return nil; d = [NSData dataWithBytesNoCopy:(void *)it->second.p length:it->second.n freeWhenDone:NO]; }
    CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)d, NULL); if (!src) return nil;
    NSDictionary *o = @{ (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES, (id)kCGImageSourceCreateThumbnailWithTransform: @YES,
                         (id)kCGImageSourceShouldCacheImmediately: @YES, (id)kCGImageSourceThumbnailMaxPixelSize: @([n hasPrefix:@"_"] ? 256 : 200) };
    CGImageRef cg = CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)o); CFRelease(src);
    if (!cg) return nil;
    UIImage *im = [UIImage imageWithCGImage:cg scale:1 orientation:UIImageOrientationUp]; CGImageRelease(cg);
    gImgCache[n] = im; return im;
}

static CGRect R(NSArray *a) { return CGRectMake([a[0] doubleValue], [a[1] doubleValue], [a[2] doubleValue], [a[3] doubleValue]); }

// Bố cục thật của TFT mobile (ngang): 5 thẻ ở TRÊN cùng bên phải, nút "Đổi lại" và vàng ở góc dưới bên phải.
// Toạ độ đo từ ảnh chụp 2048x945, đổi sang tỉ lệ 0..1.
static NSString *const kLayout = @"vn-landscape-v2";
static NSDictionary *DefaultGeometry(void) {
    NSMutableArray *slots = [NSMutableArray array];
    for (int i = 0; i < 5; i++) [slots addObject:@[@(0.3335 + i * 0.1294), @0.040, @0.1245, @0.327]];
    return @{ @"layout": kLayout, @"slots": slots,
              @"gold": @[@0.934, @0.872, @0.036, @0.055],
              @"reroll": @[@0.935, @0.645],                          // tâm nút "Đổi lại"
              @"rerollROI": @[@0.903, @0.608, @0.066, @0.053],       // vùng chữ "Đổi lại" để chụp ảnh nút
              @"rerollSearch": @[@0.80, @0.45, @0.20, @0.40] };      // vùng tìm nút
}
static void loadConfig(void) {
    NSString *p = [dir() stringByAppendingPathComponent:@"config.json"];
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:p]) {
        NSMutableDictionary *def = [@{ @"champions": @[], @"threshold": @0.65, @"margin": @0.04, @"sleep": @0.05, @"rerollCooldown": @0.35,
                                       @"economy": @NO, @"minGold": @56, @"compsURL": @"", @"matchName": @YES } mutableCopy];
        [def addEntriesFromDictionary:DefaultGeometry()];
        [[NSJSONSerialization dataWithJSONObject:def options:NSJSONWritingPrettyPrinted error:nil] writeToFile:p atomically:YES];
    }
    NSMutableDictionary *c = [[NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:p] options:0 error:nil] mutableCopy];
    if (![c[@"layout"] isEqual:kLayout]) {   // config cũ có toạ độ PC: sao lưu rồi thay bằng toạ độ điện thoại
        [fm removeItemAtPath:[p stringByAppendingString:@".old"] error:nil]; [fm copyItemAtPath:p toPath:[p stringByAppendingString:@".old"] error:nil];
        [c addEntriesFromDictionary:DefaultGeometry()];
        [[NSJSONSerialization dataWithJSONObject:c options:NSJSONWritingPrettyPrinted error:nil] writeToFile:p atomically:YES];
    }
    gCfg = c;
    gSeason = c[@"season"] ?: @"19";
    NSMutableArray *sl = [NSMutableArray array];
    for (NSArray *a in c[@"slots"]) [sl addObject:[NSValue valueWithCGRect:R(a)]];
    gSlots = sl; gGoldROI = R(c[@"gold"]);
    gRerollPt = CGPointMake([c[@"reroll"][0] doubleValue], [c[@"reroll"][1] doubleValue]);
    gChamps = c[@"champions"] ?: @[];
    gThreshold = [c[@"threshold"] doubleValue]; gMargin = [c[@"margin"] doubleValue];
    gSleep = [c[@"sleep"] doubleValue]; gRerollCD = [c[@"rerollCooldown"] doubleValue];
    gEconomy = [c[@"economy"] boolValue]; gMinGold = [c[@"minGold"] intValue];
    gMatchName = c[@"matchName"] ? [c[@"matchName"] boolValue] : YES;
    gRerollDetect = [c[@"rerollDetect"] boolValue];
    gRerollROI = R(c[@"rerollROI"]); gRerollSearch = R(c[@"rerollSearch"]);
    NSDictionary *aiDef = @{ @"stageROI": @[@0.40, @0.010, @0.080, @0.060], @"levelROI": @[@0.045, @0.870, @0.060, @0.060], @"hpROI": @[@0.012, @0.400, @0.050, @0.050] };
    for (NSString *k in aiDef) if (!c[k]) c[k] = aiDef[k];        // vùng mặc định ước chừng, cần chỉnh theo máy (xem README)
    gStageROI = R(c[@"stageROI"]); gLevelROI = R(c[@"levelROI"]); gHpROI = R(c[@"hpROI"]);
    gAI = [c[@"ai"] boolValue]; gAIRisk = [c[@"aiRisk"] doubleValue];
}

// ---------- chụp frame Metal ----------
static id<MTLTexture> gCur, gPrev;
static NSObject *gLock; static volatile BOOL gCapWanted = YES, gFlipped = NO;
static IMP gOrigNext;

static id swz_nextDrawable(CAMetalLayer *self, SEL _cmd) {
    // framebufferOnly=NO làm game chậm hơn: chỉ bật khi tool cần đọc màn hình (đang lăn/mua/thu thập hoặc menu đang mở)
    if (gCapWanted) { if (self.framebufferOnly) { self.framebufferOnly = NO; gFlipped = YES; } }
    else if (gFlipped && !self.framebufferOnly) { self.framebufferOnly = YES; gFlipped = NO; }
    id<CAMetalDrawable> d = ((id (*)(id, SEL))gOrigNext)(self, _cmd);
    if (!d) return nil;
    @synchronized (gLock) { if (gCapWanted) { gPrev = gCur; gCur = d.texture; } else { gPrev = nil; gCur = nil; } }   // đọc frame trước (đã vẽ xong)
    return d;
}

// Lấy vùng chữ nhật (tỉ lệ 0..1) ra cv::Mat BGR
static bool grab(CGRect n, cv::Mat &out) {
    id<MTLTexture> t; @synchronized (gLock) { t = gPrev ?: gCur; }
    if (!t || t.storageMode == MTLStorageModePrivate) return false;
    MTLPixelFormat pf = t.pixelFormat;
    if (pf != MTLPixelFormatBGRA8Unorm && pf != MTLPixelFormatBGRA8Unorm_sRGB && pf != MTLPixelFormatRGBA8Unorm && pf != MTLPixelFormatRGBA8Unorm_sRGB) return false;
    if (t.framebufferOnly) return false;           // texture chỉ để hiển thị: getBytes sẽ ném lỗi
    NSUInteger W = t.width, H = t.height;
    NSUInteger x = n.origin.x * W, y = n.origin.y * H, w = n.size.width * W, h = n.size.height * H;
    if (!w || !h || x + w > W || y + h > H) return false;
    cv::Mat px((int)h, (int)w, CV_8UC4);
    [t getBytes:px.data bytesPerRow:px.step[0] fromRegion:MTLRegionMake2D(x, y, w, h) mipmapLevel:0];
    bool rgba = (t.pixelFormat == MTLPixelFormatRGBA8Unorm || t.pixelFormat == MTLPixelFormatRGBA8Unorm_sRGB);
    cv::cvtColor(px, out, rgba ? cv::COLOR_RGBA2BGR : cv::COLOR_BGRA2BGR);
    return !out.empty();
}

// ---------- template + so khớp ----------
static std::map<std::string, cv::Mat> gTpl;          // template gốc
static std::map<std::string, cv::Mat> gTplSized;     // đã resize theo kích thước ô
static cv::Size gSizedFor;

static cv::Mat tpl(NSString *name) {
    std::string k = name.UTF8String;
    auto it = gTpl.find(k); if (it != gTpl.end()) return it->second;
    cv::Mat m = cv::imread(TplFile(name).UTF8String, cv::IMREAD_COLOR);
    if (m.empty()) m = EmbMat(name);
    gTpl[k] = m; return m;
}

// Tương đương _match_template_score của bản PC: thử màu + xám trên 3 vùng cắt, lấy điểm cao nhất
static double score(const cv::Mat &slot, const cv::Mat &t) {
    if (slot.empty() || t.empty()) return -1;
    cv::Mat r; cv::resize(t, r, slot.size(), 0, 0, cv::INTER_AREA);
    int H = slot.rows, W = slot.cols;
    cv::Rect rois[3] = { {0,0,W,H}, {0,0,(int)(W*.82),(int)(H*.82)}, {(int)(W*.08),(int)(H*.08),(int)(W*.84),(int)(H*.70)} };
    double best = -1;
    for (auto &rc : rois) {
        if (rc.width < 8 || rc.height < 8) continue;
        cv::Mat a = slot(rc), b = r(rc), ga, gb, res;
        double v;
        cv::matchTemplate(a, b, res, cv::TM_CCOEFF_NORMED); cv::minMaxLoc(res, 0, &v); best = std::max(best, v);
        cv::cvtColor(a, ga, cv::COLOR_BGR2GRAY); cv::cvtColor(b, gb, cv::COLOR_BGR2GRAY);
        cv::matchTemplate(ga, gb, res, cv::TM_CCOEFF_NORMED); cv::minMaxLoc(res, 0, &v); best = std::max(best, v);
    }
    return best;
}

// ---------- OCR vàng bằng Vision ----------
static int readGold(void) {
    cv::Mat m; if (!grab(gGoldROI, m)) return 999;
    cv::resize(m, m, cv::Size(), 3, 3, cv::INTER_CUBIC);
    cv::Mat rgba; cv::cvtColor(m, rgba, cv::COLOR_BGR2RGBA);
    NSData *d = [NSData dataWithBytes:rgba.data length:rgba.total() * 4];
    CGDataProviderRef dp = CGDataProviderCreateWithCFData((__bridge CFDataRef)d);
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGImageRef img = CGImageCreate(rgba.cols, rgba.rows, 8, 32, rgba.step[0], cs, kCGImageAlphaPremultipliedLast | kCGBitmapByteOrderDefault, dp, NULL, false, kCGRenderingIntentDefault);
    __block int gold = 0;
    VNRecognizeTextRequest *rq = [[VNRecognizeTextRequest alloc] initWithCompletionHandler:^(VNRequest *r, NSError *e) {
        for (VNRecognizedTextObservation *o in r.results) {
            NSString *s = [[[o topCandidates:1].firstObject.string componentsSeparatedByCharactersInSet:[[NSCharacterSet decimalDigitCharacterSet] invertedSet]] componentsJoinedByString:@""];
            if (s.length) { gold = s.intValue; break; }
        }
    }];
    rq.recognitionLevel = VNRequestTextRecognitionLevelFast; rq.usesLanguageCorrection = NO;
    [[[VNImageRequestHandler alloc] initWithCGImage:img options:@{}] performRequests:@[rq] error:nil];
    CGImageRelease(img); CGColorSpaceRelease(cs); CGDataProviderRelease(dp);
    return gold;
}

// ---------- nhận diện tướng bằng tên (OCR) ----------
// Thẻ trong cửa hàng có tên tướng ở thanh dưới; đọc tên rồi so với danh sách tướng, không phụ thuộc ảnh mẫu.
static NSString *ocrMat(const cv::Mat &m, double scale, BOOL accurate = NO) {
    if (m.empty()) return @"";
    cv::Mat big, rgba; cv::resize(m, big, cv::Size(), scale, scale, cv::INTER_CUBIC); cv::cvtColor(big, rgba, cv::COLOR_BGR2RGBA);
    NSData *d = [NSData dataWithBytes:rgba.data length:rgba.total() * 4];
    CGDataProviderRef dp = CGDataProviderCreateWithCFData((__bridge CFDataRef)d); CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGImageRef img = CGImageCreate(rgba.cols, rgba.rows, 8, 32, rgba.step[0], cs, kCGImageAlphaPremultipliedLast | kCGBitmapByteOrderDefault, dp, NULL, false, kCGRenderingIntentDefault);
    NSMutableString *out = [NSMutableString string];
    VNRecognizeTextRequest *rq = [[VNRecognizeTextRequest alloc] initWithCompletionHandler:^(VNRequest *r, NSError *e) {
        for (VNRecognizedTextObservation *o in r.results) { NSString *t = [o topCandidates:1].firstObject.string; if (t) [out appendString:t]; }
    }];
    rq.recognitionLevel = accurate ? VNRequestTextRecognitionLevelAccurate : VNRequestTextRecognitionLevelFast; rq.usesLanguageCorrection = NO;
    [[[VNImageRequestHandler alloc] initWithCGImage:img options:@{}] performRequests:@[rq] error:nil];
    CGImageRelease(img); CGColorSpaceRelease(cs); CGDataProviderRelease(dp);
    return out;
}
static std::string normName(NSString *s) {                  // chữ thường, bỏ khoảng trắng, dấu ' . & ...
    std::string r;
    for (NSUInteger i = 0; i < s.length; i++) {
        unichar c = [s characterAtIndex:i];
        if (c == '|') c = 'l';
        if (!(c < 128 && isalnum(c))) continue;
        c = (unichar)tolower(c);
        if (c == 'i' || c == '1') c = 'l';      // I / l / i / 1 rất dễ nhầm trong font thẻ (Illaoi, Lillia, Elise...)
        else if (c == '0') c = 'o';
        r += (char)c;
    }
    return r;
}
static int lev(const std::string &a, const std::string &b) {
    std::vector<int> p(b.size() + 1), q(b.size() + 1); for (size_t j = 0; j <= b.size(); j++) p[j] = (int)j;
    for (size_t i = 1; i <= a.size(); i++) { q[0] = (int)i;
        for (size_t j = 1; j <= b.size(); j++) q[j] = std::min(std::min(p[j] + 1, q[j - 1] + 1), p[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1));
        p.swap(q); }
    return p[b.size()];
}
static NSString *champFromText(NSString *txt);
static NSString *gNameLast[5]; static cv::Mat gNameSig[5];
// Vùng chữ tên đo từ ảnh shop thật 2048x945 (thẻ 254x309): chữ nằm ở y 0.877..0.926, x 0.05..0.45 của thẻ.
// Lấy từ y 0.855 đến 0.945 để bỏ đường kẻ xanh phía trên và viền thẻ phía dưới; x đến 0.74 để chừa biểu tượng giá vàng.
static CGRect NameRect(CGRect slot) {
    return CGRectMake(slot.origin.x + slot.size.width * 0.030, slot.origin.y + slot.size.height * 0.855,
                      slot.size.width * 0.710, slot.size.height * 0.090);
}
// Chữ tên là màu trắng/kem trên nền xanh đậm: tách chữ bằng ngưỡng sáng, đảo thành chữ đen nền trắng,
// thêm viền trắng rồi phóng to. Vision đọc tốt hơn nhiều so với ảnh gradient xanh gốc.
static cv::Mat nameMask(const cv::Mat &bgr) {
    cv::Mat g, m; cv::cvtColor(bgr, g, cv::COLOR_BGR2GRAY);
    double mx; cv::minMaxLoc(g, 0, &mx);
    if (mx < 150) return cv::Mat();                          // không có chữ sáng (ô trống / đã mua / không phải shop)
    double thr = std::max(135.0, mx * 0.68);
    cv::threshold(g, m, thr, 255, cv::THRESH_BINARY);
    if (cv::countNonZero(m) < 25) return cv::Mat();
    return m;                                                // chữ = 255
}
static cv::Mat ocrReady(const cv::Mat &mask) {              // chữ đen nền trắng, có viền, 3 kênh
    cv::Mat inv, pad, out; cv::bitwise_not(mask, inv);
    cv::copyMakeBorder(inv, pad, 10, 10, 14, 14, cv::BORDER_CONSTANT, cv::Scalar(255));
    cv::cvtColor(pad, out, cv::COLOR_GRAY2BGR); return out;
}
// Dự phòng: so dòng tên với dòng tên của các ảnh mẫu lấy từ shop thật (thẻ cùng tỉ lệ ~0.82).
static std::map<std::string, cv::Mat> gNameTpl;
static cv::Mat nameTplFor(NSString *c) {
    std::string k = c.UTF8String; auto it = gNameTpl.find(k); if (it != gNameTpl.end()) return it->second;
    cv::Mat out, t = tpl(c);
    if (!t.empty() && fabs((double)t.cols / t.rows - 0.822) < 0.03) {
        cv::Mat card; cv::resize(t, card, cv::Size(254, 309), 0, 0, cv::INTER_AREA);
        CGRect nr = NameRect(CGRectMake(0, 0, 1, 1));
        cv::Mat strip = card(cv::Rect((int)(nr.origin.x * 254), (int)(nr.origin.y * 309), (int)(nr.size.width * 254), (int)(nr.size.height * 309)));
        out = nameMask(strip);
    }
    gNameTpl[k] = out; return out;
}
static NSString *nameByTemplate(const cv::Mat &mask) {      // trả về tên tướng (trong danh sách đang mua) nếu dòng tên khớp >= 0.72
    NSString *best = nil; double bs = 0.72, second = 0;
    for (NSString *c in gChamps) {
        cv::Mat t = nameTplFor(c); if (t.empty()) continue;
        cv::Mat a = mask, b = t;
        if (b.cols > a.cols + 6 || b.rows > a.rows + 4) continue;
        cv::Mat A, B; cv::copyMakeBorder(a, A, 3, 3, 8, 8, cv::BORDER_CONSTANT, cv::Scalar(0));
        // so cả hai hướng kích thước: cắt phần thừa của mẫu để mẫu luôn nhỏ hơn ảnh
        B = b(cv::Rect(0, 0, std::min(b.cols, A.cols), std::min(b.rows, A.rows)));
        cv::Mat res; cv::matchTemplate(A, B, res, cv::TM_CCOEFF_NORMED);
        double v; cv::minMaxLoc(res, 0, &v);
        if (v > bs) { second = bs; bs = v; best = c; } else if (v > second) second = v;
    }
    return best;
}
// Đọc tên ở dòng tên của ô i. Hình không đổi thì dùng lại kết quả cũ để đỡ tốn máy.
static NSString *slotName(int i, CGRect slot) {
    cv::Mat m; if (!grab(NameRect(slot), m)) return nil;
    cv::Mat g, sig; cv::cvtColor(m, g, cv::COLOR_BGR2GRAY); cv::resize(g, sig, cv::Size(32, 8), 0, 0, cv::INTER_AREA);
    if (!gNameSig[i].empty() && cv::norm(sig, gNameSig[i], cv::NORM_L1) / 256.0 < 4) return gNameLast[i];
    gNameSig[i] = sig; gNameLast[i] = nil;
    cv::Mat mask = nameMask(m); if (mask.empty()) return nil;
    cv::Mat ready = ocrReady(mask);
    NSString *nm = champFromText(ocrMat(ready, 3.0, NO));                     // nhanh trước
    if (!nm) nm = champFromText(ocrMat(ready, 4.0, YES));                     // hụt thì đọc kỹ
    if (!nm) nm = nameByTemplate(mask);                                       // vẫn hụt thì so ảnh dòng tên
    gNameLast[i] = nm; return nm;
}

// ---------- tap giả ----------
static UIWindow *gOverlay;
static void tapNorm(CGPoint n) {
    dispatch_sync(dispatch_get_main_queue(), ^{
        UIWindow *w = nil;
        for (UIWindow *c in UIApplication.sharedApplication.windows) if (c != gOverlay && !c.hidden) { w = c; if (c.isKeyWindow) break; }
        if (!w) return;
        CGPoint p = CGPointMake(n.x * w.bounds.size.width, n.y * w.bounds.size.height);
        UIView *v = [w hitTest:p withEvent:nil] ?: w;
        UITouch *t = [UITouch new];
        [t setWindow:w]; [t setView:v]; [t setTapCount:1];
        [t _setLocationInWindow:p resetPrevious:YES];
        [t setTimestamp:NSProcessInfo.processInfo.systemUptime];
        if ([t respondsToSelector:@selector(_setIsFirstTouchForView:)]) [t _setIsFirstTouchForView:YES];
        [t setPhase:UITouchPhaseBegan];
        UIEvent *e = [UIApplication.sharedApplication _touchesEvent];
        [e _clearTouches]; [e _addTouch:t forDelayedDelivery:NO];
        [UIApplication.sharedApplication sendEvent:e];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 0.03 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            [t setPhase:UITouchPhaseEnded]; [t setTimestamp:NSProcessInfo.processInfo.systemUptime];
            [e _clearTouches]; [e _addTouch:t forDelayedDelivery:NO];
            [UIApplication.sharedApplication sendEvent:e];
        });
    });
}

// ---------- nhận diện nút làm mới ----------
static cv::Mat gRerollTpl;
static NSString *RerollTplPath(void) { return [dir() stringByAppendingPathComponent:@"reroll_btn.png"]; }
static bool rerollTplReady(void) {
    if (gRerollTpl.empty()) gRerollTpl = cv::imread(RerollTplPath().UTF8String, cv::IMREAD_COLOR);
    if (gRerollTpl.empty()) gRerollTpl = EmbMat(@"_reroll_btn");          // ảnh nút làm mới nhúng sẵn
    return !gRerollTpl.empty();
}
static bool saveRerollTpl(void) {                           // mở cửa hàng rồi chụp đúng vùng nút từ khung hình hiện tại
    cv::Mat m; if (!grab(gRerollROI, m)) return false;
    cv::imwrite(RerollTplPath().UTF8String, m); gRerollTpl = m.clone(); return true;
}
// Tìm nút trong vùng tìm kiếm. Trả về true nếu điểm >= 0.75; out = tâm nút (tỉ lệ 0..1), sc = điểm khớp
static bool findReroll(CGPoint *out, double *sc) {
    *sc = 0; if (!rerollTplReady()) return false;
    cv::Mat m; if (!grab(gRerollSearch, m)) return false;
    // Dò nhiều tỉ lệ vì ảnh nút nhúng sẵn có thể khác kích thước so với nút thật trên máy
    double bv = -1; cv::Point bl; cv::Size bs;
    for (double k : {1.0, 0.9, 1.1, 0.8, 1.2, 0.7, 1.3, 0.6, 1.5}) {
        cv::Mat t; if (k == 1.0) t = gRerollTpl; else cv::resize(gRerollTpl, t, cv::Size(), k, k, k < 1 ? cv::INTER_AREA : cv::INTER_LINEAR);
        if (m.cols < t.cols || m.rows < t.rows || t.cols < 16 || t.rows < 16) continue;
        cv::Mat res; cv::matchTemplate(m, t, res, cv::TM_CCOEFF_NORMED);
        double v; cv::Point loc; cv::minMaxLoc(res, 0, &v, 0, &loc);
        if (v > bv) { bv = v; bl = loc; bs = t.size(); }
        if (v >= 0.9) break;
    }
    *sc = MAX(bv, 0.0);
    if (bv < 0.75) return false;
    out->x = gRerollSearch.origin.x + (bl.x + bs.width / 2.0) / m.cols * gRerollSearch.size.width;
    out->y = gRerollSearch.origin.y + (bl.y + bs.height / 2.0) / m.rows * gRerollSearch.size.height;
    return true;
}

// ---------- vòng lặp chính ----------
static volatile BOOL gBuyOn = NO, gRollOn = NO, gCollect = NO;
static volatile int gRolls = 0, gBuys = 0, gGold = -1;
static double gBusyUntil[5], gNextReroll = 0;
static int gScanGen = 0, gSlotGen[5]; static BOOL gSlotMiss[5]; static cv::Mat gSlotSig[5];   // ô không đổi + lần trước không khớp -> bỏ qua
static NSTimeInterval now_(void) { return NSProcessInfo.processInfo.systemUptime; }


// ---------- AI xoay thông minh ----------
// Không có dữ liệu trận của đối thủ nên đây là bộ ước lượng theo kinh nghiệm (không phải dự đoán chắc chắn):
// đọc vòng, cấp, máu, vàng từ màn hình rồi chọn mốc vàng giữ lại và chỉ lăn khi vàng cao hơn mốc đó.
static int gStageMaj = 0, gStageMin = 0, gLevel = 0, gHp = -1, gAIFloor = 0, gBuysAtStage = 0; static double gAIp = -1, gAINextSense = 0;
static NSString *gAIInfo = @"";
static NSString *hudText(CGRect roi, double scale, BOOL accurate) { cv::Mat m; if (!grab(roi, m)) return @""; return ocrMat(m, scale, accurate); }
static int firstInt(NSString *s, int lo, int hi) {            // số nguyên đầu tiên nằm trong [lo, hi]
    NSScanner *sc = [NSScanner scannerWithString:s]; NSCharacterSet *dg = NSCharacterSet.decimalDigitCharacterSet;
    while (!sc.isAtEnd) {
        [sc scanUpToCharactersFromSet:dg intoString:nil]; NSString *num = nil; if (![sc scanCharactersFromSet:dg intoString:&num]) break;
        int v = num.intValue; if (v >= lo && v <= hi) return v;
    }
    return -1;
}
static BOOL parseStage(NSString *s, int *a, int *b) {         // "3-2" -> (3, 2); chấp nhận dấu gạch khác hoặc 2 chữ số liền nhau
    static NSRegularExpression *re; if (!re) re = [NSRegularExpression regularExpressionWithPattern:@"([1-9])\\s*[-–—~:.]\\s*([1-7])" options:0 error:nil];
    NSTextCheckingResult *m = [re firstMatchInString:s options:0 range:NSMakeRange(0, s.length)];
    if (m) { *a = [s substringWithRange:[m rangeAtIndex:1]].intValue; *b = [s substringWithRange:[m rangeAtIndex:2]].intValue; return YES; }
    NSString *d = [[s componentsSeparatedByCharactersInSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet] componentsJoinedByString:@""];
    if (d.length == 2) { int x = [d substringToIndex:1].intValue, y = [d substringFromIndex:1].intValue; if (x >= 1 && x <= 9 && y >= 1 && y <= 7) { *a = x; *b = y; return YES; } }
    return NO;
}
static double AIWinEstimate(void) {                            // tỉ lệ thắng ước lượng của trận tới (0.05..0.95), -1 nếu chưa đọc được vòng
    if (!gStageMaj) return -1;
    static const double expLv[] = {0, 2, 4, 6, 7.5, 8.5, 9, 9.5, 10, 10};   // cấp thường thấy ở đầu mỗi chặng
    int i = MIN(gStageMaj, 8); double exp0 = expLv[i] + (expLv[i + 1] - expLv[i]) * (gStageMin - 1) / 6.0;
    double lvl = gLevel > 0 ? gLevel - exp0 : 0;                // cao hơn cấp chuẩn thì mạnh hơn
    double buys = MIN(gBuys - gBuysAtStage, 8);                 // số tướng mục tiêu đã mua trong chặng này
    double hpT = gHp >= 0 ? (gHp - 50) / 100.0 : 0;
    double z = 0.15 + 0.45 * lvl + 0.10 * buys + 0.8 * hpT;
    return MAX(0.05, MIN(0.95, 1.0 / (1.0 + exp(-z))));
}
static int AIFloorCalc(void) {                                 // vàng tối thiểu giữ lại (vàng <= mốc này thì không lăn)
    if (!gStageMaj) return gMinGold;                           // chưa đọc được vòng: dùng mốc người dùng đặt
    double hp = gHp >= 0 ? gHp : 70; int f;
    if (gStageMaj <= 2) f = 50;
    else if (gStageMaj == 3) f = hp >= 60 ? 50 : (hp >= 35 ? 30 : 10);
    else f = hp >= 70 ? 40 : (hp >= 45 ? 20 : 0);
    if (gAIp >= 0) { if (gAIp < 0.35) f -= 20; else if (gAIp > 0.65) f += 10; }
    f -= (int)(gAIRisk * 25);
    return MAX(0, MIN(100, f));
}
static void AILog(void) {                                      // ghi mỗi khi sang vòng mới, để sau này có dữ liệu huấn luyện mô hình thật
    NSString *p = [dir() stringByAppendingPathComponent:@"ai_log.csv"]; NSFileManager *fm = NSFileManager.defaultManager;
    if (![fm fileExistsAtPath:p]) [@"time,stage,level,hp,gold,win_est,floor,rolls,buys\n" writeToFile:p atomically:YES encoding:NSUTF8StringEncoding error:nil];
    NSString *ln = [NSString stringWithFormat:@"%.0f,%d-%d,%d,%d,%d,%.2f,%d,%d,%d\n", NSDate.date.timeIntervalSince1970, gStageMaj, gStageMin, gLevel, gHp, (int)gGold, gAIp, gAIFloor, (int)gRolls, (int)gBuys];
    NSFileHandle *h = [NSFileHandle fileHandleForWritingAtPath:p]; [h seekToEndOfFile]; [h writeData:[ln dataUsingEncoding:NSUTF8StringEncoding]]; [h closeFile];
}
static void AISense(void) {                                    // đọc HUD mỗi ~1.5 giây (OCR khá tốn nên không đọc mỗi vòng quét)
    if (now_() < gAINextSense) return; gAINextSense = now_() + 1.5;
    int a, b;
    if (parseStage(hudText(gStageROI, 3, NO), &a, &b) && (a != gStageMaj || b != gStageMin)) { gStageMaj = a; gStageMin = b; gBuysAtStage = gBuys; gAIp = AIWinEstimate(); gAIFloor = AIFloorCalc(); AILog(); }
    int lv = firstInt(hudText(gLevelROI, 3, NO), 1, 10); if (lv > 0) gLevel = lv;
    int hp = firstInt(hudText(gHpROI, 3, NO), 0, 100); if (hp >= 0) gHp = hp;
    gAIp = AIWinEstimate(); gAIFloor = AIFloorCalc();
    gAIInfo = gStageMaj ? [NSString stringWithFormat:@"Vòng %d-%d · Cấp %@ · Máu %@ · Thắng ước lượng %@ · Giữ ≥ %d vàng", gStageMaj, gStageMin, gLevel > 0 ? @(gLevel).stringValue : @"?", gHp >= 0 ? @(gHp).stringValue : @"?", gAIp >= 0 ? [NSString stringWithFormat:@"~%.0f%%", gAIp * 100] : @"?", gAIFloor]
                        : @"Chưa đọc được vòng đấu: đang dùng mốc vàng thủ công. Bấm Dò HUD để kiểm tra vùng đọc.";
}
static NSString *AIProbe(void) {                               // đọc thử một lần và lưu ảnh từng vùng để chỉnh toạ độ
    struct { CGRect r; const char *n; } z[3] = { {gStageROI, "hud_stage"}, {gLevelROI, "hud_level"}, {gHpROI, "hud_hp"} };
    for (auto &q : z) { cv::Mat m; if (grab(q.r, m)) cv::imwrite([dir() stringByAppendingPathComponent:[NSString stringWithFormat:@"%s.png", q.n]].UTF8String, m); }
    int a = 0, b = 0; BOOL st = parseStage(hudText(gStageROI, 3, NO), &a, &b);
    int lv = firstInt(hudText(gLevelROI, 3, NO), 1, 10), hp = firstInt(hudText(gHpROI, 3, NO), 0, 100), g = readGold();
    return [NSString stringWithFormat:@"Vòng %@ · Cấp %@ · Máu %@ · Vàng %@", st ? [NSString stringWithFormat:@"%d-%d", a, b] : @"?", lv > 0 ? @(lv).stringValue : @"?", hp >= 0 ? @(hp).stringValue : @"?", g == 999 ? @"?" : @(g).stringValue];
}

// Trả về số ô vừa click
static int scanAndBuy(void) {
    int bought = 0; size_t n = MIN(gSlots.count, 5u);
    for (size_t i = 0; i < n; i++) {
        if (now_() < gBusyUntil[i]) continue;                 // ô đang chờ xác nhận mua
        CGRect r = gSlots[i].CGRectValue; cv::Mat slot;
        double best = -1, second = -1; NSString *bn = nil; bool ok = false;
        if (gMatchName) {                                     // đọc tên trên thẻ
            NSString *nm = slotName((int)i, r);
            if (nm && [gChamps containsObject:nm]) { bn = nm; best = 1; ok = true; }
        } else {                                              // so ảnh mẫu
            if (!grab(r, slot)) continue;
            cv::Mat g0, sig; cv::cvtColor(slot, g0, cv::COLOR_BGR2GRAY); cv::resize(g0, sig, cv::Size(24, 12), 0, 0, cv::INTER_AREA);
            if (gSlotMiss[i] && gSlotGen[i] == gScanGen && !gSlotSig[i].empty() && cv::norm(sig, gSlotSig[i], cv::NORM_L1) / 288.0 < 3) continue;
            gSlotSig[i] = sig;
            for (NSString *c in gChamps) {
                double v = score(slot, tpl(c));
                if (v > best) { second = best; best = v; bn = c; } else if (v > second) second = v;
            }
            ok = bn && best >= gThreshold && !(second >= 0 && best - second < gMargin);
            gSlotMiss[i] = !ok; gSlotGen[i] = gScanGen;
        }
        if (ok) {
            tapNorm(CGPointMake(CGRectGetMidX(r), CGRectGetMidY(r)));
            gBusyUntil[i] = now_() + 0.4; bought++; gBuys++;
            NSLog(@"[AutoTFT] buy %@ slot %zu score %.2f", bn, i, best);
        }
    }
    return bought;
}

// ---------- tự thu thập ảnh thẻ tướng ----------
// Mỗi lần quét: thẻ nào chưa giống ảnh nào đã có (templates/ + collected/) thì lưu vào collected/ để đặt tên sau.
static std::vector<cv::Mat> gKnown;
static volatile BOOL gKnownLoaded = NO;
static void loadKnown(void) {
    gKnown.clear();
    for (NSString *sub in @[[dir() stringByAppendingPathComponent:@"templates"], CollDir()]) {
        for (NSString *f in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:sub error:nil]) {
            if (![f.pathExtension.lowercaseString isEqualToString:@"png"]) continue;
            cv::Mat m = cv::imread([sub stringByAppendingPathComponent:f].UTF8String, cv::IMREAD_COLOR);
            if (!m.empty()) gKnown.push_back(m);
        }
    }
    EmbInit(); for (auto &kv : gEmb) { if (kv.first[0] == '_') continue; cv::Mat m = EmbMat([NSString stringWithUTF8String:kv.first.c_str()]); if (!m.empty()) gKnown.push_back(m); }
    gKnownLoaded = YES;
}
static void collectScan(void) {
    if (!gKnownLoaded) loadKnown();
    for (size_t i = 0; i < MIN(gSlots.count, 5u); i++) {
        cv::Mat m; if (!grab(gSlots[i].CGRectValue, m)) continue;
        cv::Mat g; cv::cvtColor(m, g, cv::COLOR_BGR2GRAY);
        cv::Scalar mean, sd; cv::meanStdDev(g, mean, sd);
        if (sd[0] < 18) continue;                              // ô trống / màn hình không phải shop
        double best = -1; for (auto &k : gKnown) best = std::max(best, score(m, k));
        if (best >= 0.82) continue;                            // đã có ảnh giống
        NSString *fn = [NSString stringWithFormat:@"c_%lld_%zu.png", (long long)([NSDate date].timeIntervalSince1970 * 1000), i];
        cv::imwrite([CollDir() stringByAppendingPathComponent:fn].UTF8String, m);
        gKnown.push_back(m.clone());
    }
}

static void loop(void) {
    int idle = 0;
    while (1) {
        if (gLicOK && gLicExp > 0 && gLicExp < (long long)NSDate.date.timeIntervalSince1970) gLicOK = NO;   // hết hạn giữa chừng
        if (!gLicOK) { usleep(300000); continue; }                                   // chưa có key hợp lệ thì không làm gì
        if (gCollect) { @autoreleasepool { collectScan(); } }
        BOOL active = gBuyOn || gRollOn;
        if (!active || (!gChamps.count && !gCollect)) { usleep(gCollect ? 250000 : 100000); continue; }
        BOOL acted = NO;
        @autoreleasepool {
            if (gBuyOn && scanAndBuy() > 0) acted = YES;
            if (gRollOn && now_() >= gNextReroll) {
                bool pending = false; for (int i = 0; i < 5; i++) if (now_() < gBusyUntil[i]) pending = true;
                bool canRoll = !pending;
                int floorG = gMinGold; BOOL useFloor = gEconomy;
                if (gAI) { AISense(); floorG = gAIFloor; useFloor = YES; }
                if (useFloor) { int g = readGold(); gGold = g; if (g <= floorG) canRoll = false; }
                CGPoint rp = gRerollPt;
                if (canRoll && gRerollDetect && rerollTplReady()) {   // có ảnh nút: chỉ lăn khi thấy nút, bấm đúng vị trí tìm được
                    if (now_() >= gRerollNextFind) {
                        CGPoint q; double sc; gRerollHave = findReroll(&q, &sc); if (gRerollHave) gRerollFound = q;
                        gRerollNextFind = now_() + 1.0;
                    }
                    if (gRerollHave) rp = gRerollFound; else canRoll = false;
                }
                if (canRoll) { tapNorm(rp); gRolls++; gNextReroll = now_() + gRerollCD; acted = YES; }
            }
        }
        idle = acted ? 0 : MIN(idle + 1, 6);                                       // cửa hàng không đổi: quét thưa dần (tối đa ~3.4 lần), có thao tác thì quét dày lại
        double mult = gRollOn ? 1.0 : 1.0 + idle * 0.4;
        usleep((useconds_t)(gSleep * mult * 1e6));
    }
}

// ---------- lưu config / dữ liệu đội hình ----------
static NSMutableArray<NSDictionary *> *gComps;
static void saveConfig(void) {
    if (!gCfg) return;
    gCfg[@"champions"] = gChamps ?: @[];
    gCfg[@"threshold"] = @(gThreshold); gCfg[@"sleep"] = @(gSleep); gCfg[@"rerollCooldown"] = @(gRerollCD);
    gCfg[@"economy"] = @(gEconomy); gCfg[@"minGold"] = @(gMinGold); gCfg[@"season"] = gSeason; gCfg[@"rerollDetect"] = @(gRerollDetect); gCfg[@"matchName"] = @(gMatchName); gCfg[@"ai"] = @(gAI); gCfg[@"aiRisk"] = @(gAIRisk);
    [[NSJSONSerialization dataWithJSONObject:gCfg options:NSJSONWritingPrettyPrinted error:nil] writeToFile:[dir() stringByAppendingPathComponent:@"config.json"] atomically:YES];
}
static int gSaveGen = 0;
static void SaveSoon(void) {                                   // gộp nhiều lần ghi config thành một, không ghi đĩa trên luồng giao diện mỗi lần chạm
    int g = ++gSaveGen;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ if (g == gSaveGen) saveConfig(); });
}
// comps.json: [{"name":"True Damage","champions":["Kennen","Ekko",...]}, ...]
static void loadComps(void) {
    NSString *p = [dir() stringByAppendingPathComponent:@"comps.json"];
    if (![[NSFileManager defaultManager] fileExistsAtPath:p]) {
        NSArray *sample = @[
            @{@"name": @"True Damage", @"champions": @[@"Kennen", @"Qiyana", @"Yasuo", @"Ekko", @"Senna"]},
            @{@"name": @"Pentakill", @"champions": @[@"Olaf", @"Gnar", @"Karthus", @"Kayle", @"Yorick", @"Viego", @"Mordekaiser"]},
            @{@"name": @"K/DA", @"champions": @[@"Lillia", @"Gragas", @"Ahri", @"Leona", @"Evelynn", @"KaiSa", @"Akali"]},
            @{@"name": @"Heartsteel", @"champions": @[@"Kayn", @"Sett", @"Ezreal", @"Alune", @"Yone", @"KSante", @"Aphelios"]}];
        [[NSJSONSerialization dataWithJSONObject:sample options:NSJSONWritingPrettyPrinted error:nil] writeToFile:p atomically:YES];
    }
    id j = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:p] options:0 error:nil];
    gComps = [j isKindOfClass:NSArray.class] ? [j mutableCopy] : [NSMutableArray array];
}
// Tải comps.json từ URL do bạn đặt trong config.json ("compsURL"), xem README
static void fetchComps(void (^done)(NSString *msg)) {
    NSString *u = gCfg[@"compsURL"];
    if (!u.length) { done(@"Chưa đặt compsURL trong config.json (cấu hình)"); return; }
    [[[NSURLSession sharedSession] dataTaskWithURL:[NSURL URLWithString:u] completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        id j = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (![j isKindOfClass:NSArray.class] || ![(NSArray *)j count]) { done(@"Tải lỗi hoặc sai định dạng"); return; }
            [d writeToFile:[dir() stringByAppendingPathComponent:@"comps.json"] atomically:YES];
            loadComps(); done([NSString stringWithFormat:@"Đã cập nhật %lu đội hình", (unsigned long)gComps.count]);
        });
    }] resume];
}
static void snap(void) {                                     // lưu frame để chỉnh ROI / cắt template
    cv::Mat m; if (!grab(CGRectMake(0, 0, 1, 1), m)) { NSLog(@"[AutoTFT] snap failed"); return; }
    cv::imwrite([dir() stringByAppendingPathComponent:@"frame.png"].UTF8String, m);
}

// ---------- menu ----------
#define HEX(h) [UIColor colorWithRed:(((h) >> 16) & 255) / 255.0 green:(((h) >> 8) & 255) / 255.0 blue:((h) & 255) / 255.0 alpha:1]
static CGFloat gW = 360, gH = 226;
#define kW gW
#define kH gH
static BOOL gExpanded = NO, gPick = NO, gWebLoaded = NO, gSaveMode = NO;
static NSString *gSaveFor;
static CGPoint sPrevOrigin;
@interface ATMenu : NSObject
+ (void)setup;
+ (void)collapse:(BOOL)c;
+ (void)webTap:(UITapGestureRecognizer *)g;
@end
static UIView *gPanel, *gContent, *gHeader;
static UIButton *gBubble, *gMinBtn, *gFold;
static WKWebView *gWeb;
static UIView *gTeamPage, *gTeamList, *gTraitList;
static NSInteger gTeamMode = 0;
static NSMutableArray<UIView *> *gPages;
static NSArray<UIButton *> *gTabs;
static UILabel *gChipGold, *gChipRoll, *gChipBuy, *gToast;

static UILabel *L(NSString *t, CGFloat sz, UIColor *c, UIFontWeight w) {
    UILabel *l = [UILabel new]; l.text = t; l.font = [UIFont systemFontOfSize:sz weight:w]; l.textColor = c; l.numberOfLines = 0; return l;
}
static UIButton *Pill(NSString *t, UIColor *c, void (^act)(void)) {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    [b setTitle:t forState:UIControlStateNormal]; [b setTitleColor:c forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:11 weight:UIFontWeightMedium];
    b.layer.cornerRadius = 8; b.layer.borderWidth = 1; b.layer.borderColor = c.CGColor;
    b.contentEdgeInsets = UIEdgeInsetsMake(4, 10, 4, 10);
    [b setContentHuggingPriority:1000 forAxis:UILayoutConstraintAxisHorizontal];
    [b addAction:[UIAction actionWithHandler:^(UIAction *a) { act(); }] forControlEvents:UIControlEventTouchUpInside];
    return b;
}
static UIStackView *VStack(CGFloat sp) { UIStackView *s = [UIStackView new]; s.axis = UILayoutConstraintAxisVertical; s.spacing = sp; return s; }
static UIStackView *HStack(CGFloat sp) { UIStackView *s = [UIStackView new]; s.axis = UILayoutConstraintAxisHorizontal; s.spacing = sp; s.alignment = UIStackViewAlignmentCenter; return s; }
static UIView *Card(UIView *inner) {
    UIView *c = [UIView new]; c.backgroundColor = HEX(0x1b2232); c.layer.cornerRadius = 10;
    c.layer.borderWidth = 0.5; c.layer.borderColor = HEX(0x2c364a).CGColor;
    inner.translatesAutoresizingMaskIntoConstraints = NO; [c addSubview:inner];
    [NSLayoutConstraint activateConstraints:@[
        [inner.topAnchor constraintEqualToAnchor:c.topAnchor constant:8], [inner.bottomAnchor constraintEqualToAnchor:c.bottomAnchor constant:-8],
        [inner.leadingAnchor constraintEqualToAnchor:c.leadingAnchor constant:10], [inner.trailingAnchor constraintEqualToAnchor:c.trailingAnchor constant:-10]]];
    return c;
}
static UIView *RowSwitch(NSString *t, NSString *sub, BOOL on, void (^cb)(BOOL)) {
    UIStackView *left = VStack(1);
    [left addArrangedSubview:L(t, 13, HEX(0xf2f2f2), UIFontWeightMedium)];
    if (sub) [left addArrangedSubview:L(sub, 10, HEX(0x8b94a7), UIFontWeightRegular)];
    UISwitch *sw = [UISwitch new]; sw.on = on; sw.onTintColor = HEX(0xe8b84a); sw.transform = CGAffineTransformMakeScale(0.75, 0.75);
    __weak UISwitch *ws = sw;
    [sw addAction:[UIAction actionWithHandler:^(UIAction *a) { cb(ws.on); }] forControlEvents:UIControlEventValueChanged];
    UIStackView *h = HStack(8); [h addArrangedSubview:left]; [h addArrangedSubview:sw];
    [sw setContentHuggingPriority:1000 forAxis:UILayoutConstraintAxisHorizontal];
    return Card(h);
}
static UIView *RowSlider(NSString *t, float mn, float mx, float v, NSString *fmt, void (^cb)(float)) {
    UILabel *val = L([NSString stringWithFormat:fmt, v], 12, HEX(0xe8b84a), UIFontWeightMedium);
    UIStackView *top = HStack(6); [top addArrangedSubview:L(t, 13, HEX(0xf2f2f2), UIFontWeightMedium)]; [top addArrangedSubview:val];
    [val setContentHuggingPriority:1000 forAxis:UILayoutConstraintAxisHorizontal];
    UISlider *sl = [UISlider new]; sl.minimumValue = mn; sl.maximumValue = mx; sl.value = v; sl.minimumTrackTintColor = HEX(0xe8b84a);
    __weak UISlider *wsl = sl;
    [sl addAction:[UIAction actionWithHandler:^(UIAction *a) { val.text = [NSString stringWithFormat:fmt, wsl.value]; cb(wsl.value); }] forControlEvents:UIControlEventValueChanged];
    UIStackView *v2 = VStack(4); [v2 addArrangedSubview:top]; [v2 addArrangedSubview:sl];
    return Card(v2);
}
static UIScrollView *PageWith(NSArray<UIView *> *items) {
    UIScrollView *sv = [UIScrollView new]; sv.showsVerticalScrollIndicator = NO;
    UIStackView *st = VStack(8); st.translatesAutoresizingMaskIntoConstraints = NO;
    for (UIView *v in items) [st addArrangedSubview:v];
    [sv addSubview:st];
    [NSLayoutConstraint activateConstraints:@[
        [st.topAnchor constraintEqualToAnchor:sv.contentLayoutGuide.topAnchor constant:4], [st.bottomAnchor constraintEqualToAnchor:sv.contentLayoutGuide.bottomAnchor constant:-4],
        [st.leadingAnchor constraintEqualToAnchor:sv.contentLayoutGuide.leadingAnchor], [st.trailingAnchor constraintEqualToAnchor:sv.contentLayoutGuide.trailingAnchor],
        [st.widthAnchor constraintEqualToAnchor:sv.frameLayoutGuide.widthAnchor]]];
    return sv;
}
static void Toast(NSString *m) {
    gToast.text = [NSString stringWithFormat:@"  %@  ", m]; gToast.hidden = NO; gToast.alpha = 1;
    [UIView animateWithDuration:0.3 delay:1.6 options:0 animations:^{ gToast.alpha = 0; } completion:^(BOOL f) { if (gToast.alpha == 0) gToast.hidden = YES; }];
}
static void Reload(void);
static void ReloadPage(NSInteger k);

static UIView *CompCard(NSDictionary *c, NSInteger i) {
    NSArray *ch = c[@"champions"] ?: @[]; BOOL sel = [gChamps isEqualToArray:ch];
    UIStackView *top = HStack(6);
    UILabel *num = L([NSString stringWithFormat:@"#%ld", (long)i + 1], 11, HEX(0xe8b84a), UIFontWeightMedium);
    UILabel *nm = L(c[@"name"], 13, HEX(0xf2f2f2), UIFontWeightMedium); nm.numberOfLines = 1;
    UIButton *pick = Pill(sel ? @"Đã chọn" : @"Chọn", sel ? HEX(0x4ad6b0) : HEX(0xe8b84a), ^{
        gChamps = [ch copy]; gScanGen++; SaveSoon(); Toast([NSString stringWithFormat:@"Tự Mua: %lu tướng", (unsigned long)ch.count]); ReloadPage(1);
    });
    [top addArrangedSubview:num]; [top addArrangedSubview:nm]; [top addArrangedSubview:pick];
    UIStackView *icons = HStack(3);
    for (NSString *n in [ch subarrayWithRange:NSMakeRange(0, MIN(ch.count, 9u))]) {
        UIImageView *iv = [[UIImageView alloc] initWithImage:TplImage(n)];
        iv.contentMode = UIViewContentModeScaleAspectFill; iv.clipsToBounds = YES; iv.layer.cornerRadius = 13; iv.backgroundColor = HEX(0x2c364a);
        [iv.widthAnchor constraintEqualToConstant:26].active = YES; [iv.heightAnchor constraintEqualToConstant:26].active = YES;
        [icons addArrangedSubview:iv];
    }
    UIView *sp = [UIView new]; [icons addArrangedSubview:sp];
    UIStackView *col = VStack(5); [col addArrangedSubview:top]; [col addArrangedSubview:icons];
    [col addArrangedSubview:L([ch componentsJoinedByString:@" · "], 10, HEX(0x8b94a7), UIFontWeightRegular)];
    return Card(col);
}

// ---------- dữ liệu tướng theo mùa (tên = tên file template, vd Kennen.png) ----------
static NSString *SetStr(NSString *season) {
    if ([season isEqualToString:@"19"]) return @"Elise:1,Gnar:1,Katarina:1,Kayn:1,Kennen:1,Kobuko:1,Lillia:1,Neeko:1,Olaf:1,Sett:1,Taric:1,Varus:1,Yunara:1,Ziggs:1,Zoe:1,Annie:2,Ashe:2,Camille:2,Ezreal:2,Gragas:2,Illaoi:2,Jax:2,Karthus:2,Lucian:2,Lulu:2,Lux:2,Nasus:2,Qiyana:2,RenataGlasc:2,Renekton:2,Samira:2,Seraphine:2,Tristana:2,Amumu:3,Bard:3,Braum:3,Briar:3,Draven:3,Ekko:3,Evelynn:3,Galio:3,KSante:3,KaiSa:3,Malzahar:3,Senna:3,Swain:3,Syndra:3,Tibbers:3,Viego:3,Ahri:4,Alistar:4,Alune:4,Aurora:4,Garen:4,Graves:4,Jhin:4,Jinx:4,Kayle:4,Leona:4,Locke:4,Mel:4,Shyvana:4,Thresh:4,Vayne:4,Wukong:4,Xayah:4,Yasuo:4,Yone:4,Yorick:4,Yuumi:4,Zac:4,Akali:5,AkaliTD:5,Aphelios:5,Gwen:5,Janna:5,LeeSin:5,MissFortune:5,Mordekaiser:5,Mundo:5,Nidalee:5,NunuWillump:5,Pyke:5,Rell:5,Taliyah:5,Teemo:5,TwistedFate:5,Vi:5,Vladimir:5,Zeri:5,Baron:7,Rakan:7,Smeech:7,Sona:7";
    if ([season isEqualToString:@"17"]) return @"Aatrox:1,Akali:2,AurelionSol:4,Aurora:3,Bard:5,BelVeth:2,Blitzcrank:5,Briar:1,Caitlyn:1,ChoGath:1,Corki:4,Diana:3,Ezreal:1,Fiora:5,Fizz:3,Galio:4,Gnar:2,Gragas:2,Graves:5,Gwen:2,Illaoi:3,Jax:2,Jhin:5,Jinx:2,Kaisa:3,Karma:4,Kindred:4,LeBlanc:4,Leona:1,Lissandra:1,Lulu:3,Maokai:3,MasterYi:4,Meepsie:2,Milio:2,MissFortune:3,Mordekaiser:2,Morgana:5,Nami:4,Nasus:1,NunuWillump:4,Ornn:3,Pantheon:2,Poppy:1,Pyke:2,Rammus:4,RekSai:1,Rhaast:3,Riven:4,Samira:3,Shen:5,Sona:5,TahmKench:4,Talon:1,Teemo:1,TwistedFate:1,Urgot:3,Veigar:1,Vex:5,Viktor:3,Xayah:4,Zed:5,Zoe:2";
    if ([season isEqualToString:@"4.5"]) return @"Aatrox:4,Akali:3,Annie:2,AurelionSol:4,Azir:5,Brand:1,Braum:2,ChoGath:4,Darius:3,Diana:1,Elise:1,Fiora:1,Garen:1,Irelia:3,Janna:2,Jarvan:2,Jax:2,Kalista:3,Katarina:3,Kayle:4,Kennen:3,Kindred:3,LeeSin:5,Lulu:2,Maokai:1,Morgana:4,Nasus:1,Nautilus:2,Neeko:3,Nidalee:1,Nunu:3,Olaf:4,Ornn:5,Pyke:2,Rakan:2,Samira:5,Sejuani:4,Sett:5,Shen:4,Shyvana:3,Sivir:3,Swain:5,TahmKench:1,Talon:4,Teemo:2,Tristana:1,Tryndamere:4,TwistedFate:1,Veigar:3,Vi:2,Vladimir:2,WuKong:1,Xayah:4,Yasuo:1,Yone:5,Yuumi:3,Zed:2,Zilean:5";
    return @"Aatrox:5,Ahri:3,Ambessa:4,Anivia:1,Annie:5,Aphelios:2,Ashe:2,AurelionSol:7,Azir:5,Bard:2,Baron:7,BelVeth:4,Blitzcrank:1,Braum:4,Briar:1,Brock:7,Caitlyn:1,ChoGath:2,Darius:3,Diana:4,Draven:3,Ekko:2,Fiddlesticks:5,Fizz:4,Galio:5,Gangplank:3,Garen:4,Graves:2,Gwen:3,Illaoi:1,JarvanIV:1,Jhin:1,Jinx:3,KaiSa:4,Kalista:4,Kennen:3,Kindred:5,Kobuko:3,KogMaw:1,LeBlanc:3,Leona:3,Lissandra:4,Loris:3,Lucian:5,Lulu:1,Lux:4,Malzahar:3,Mel:5,Milio:3,MissFortune:4,Mundo:3,Nasus:4,Nautilus:3,Neeko:2,Nidalee:4,Orianna:2,Ornn:5,Poppy:2,Qiyana:1,RekSai:2,Renekton:4,RiftHerald:4,Rumble:1,Ryze:7,Sejuani:3,Seraphine:4,Sett:5,Shen:1,Shyvana:5,Singed:4,Sion:2,Skarner:4,Sona:1,Swain:4,Sylas:7,THex:5,TahmKench:5,Taric:4,Teemo:2,Thresh:5,Tristana:2,Tryndamere:2,TwistedFate:2,Vayne:3,Veigar:4,Vi:2,Viego:1,Volibear:5,Warwick:4,WuKong:4,Xerath:5,XinZhao:2,Yasuo:2,Yone:4,Yorick:2,Yunara:4,Zaahen:7,Ziggs:5,Zilean:5,Zoe:3";
}
static NSDictionary<NSString *, NSNumber *> *CostMap(NSString *season) {
    static NSMutableDictionary *cache; if (!cache) cache = [NSMutableDictionary dictionary];
    NSMutableDictionary *m = cache[season]; if (m) return m;
    m = [NSMutableDictionary dictionary];
    for (NSString *p in [SetStr(season) componentsSeparatedByString:@","]) {
        NSArray *kv = [p componentsSeparatedByString:@":"]; if (kv.count == 2) m[kv[0]] = @([kv[1] intValue]);
    }
    cache[season] = m; return m;
}
static int CostOf(NSString *n) {
    NSNumber *c = CostMap(gSeason)[n];
    if (!c) for (NSString *s in @[@"19", @"16", @"17", @"4.5"]) { c = CostMap(s)[n]; if (c) break; }
    return c.intValue;
}
// ---------- dữ liệu hệ (tộc/mệnh) mùa 19, lấy từ ảnh danh sách tướng ----------
// Định dạng: Tên:Hệ1;Hệ2,Tên2:...  (Tên = tên file template)
static NSString *TraitStr(void) {
    return @"Katarina:Classical;Slayer,Kayn:Heartsteel;Slayer,Kennen:True Damage;Bodyguard,Kobuko:Hyperpop;Frontman,Lillia:K/DA;Bodyguard,Neeko:K/DA;Encore;Prodigy,Olaf:Pentakill;Rock;Juggernaut,Sett:Heartsteel;Frontman;Collab,Taric:Beach Pop;Juggernaut,Varus:Rock;Encore,Yunara:Ionic Spark;Swiftstriker,Ziggs:Hyperpop;Arcanist;Swiftstriker,Zoe:Beach Pop;Arcanist,Annie:Ionic Spark;Arcanist;Juggernaut,Ashe:Beach Pop;Swiftstriker,Camille:Rock;Slayer,Ezreal:Heartsteel;Encore,Gragas:K/DA;Juggernaut;Collab,Illaoi:Illbeats;Frontman,Jax:EDM;Bodyguard;Swiftstriker,Karthus:Pentakill;Arcanist;Collab,Lucian:Jazz;Hitmaker;Encore,Lulu:Hyperpop;Choreographer,Lux:Ionic Spark;Prodigy,Nasus:Classical;Bodyguard,Qiyana:True Damage;Renegade,RenataGlasc:Classical;Choreographer,Renekton:Beach Pop;Frontman,Samira:Classical;Renegade;Trickshot,Seraphine:Indie,Tristana:Hyperpop;Hitmaker,Elise:Ionic Spark;Frontman,Gnar:Pentakill;Trickshot,Amumu:Emo,Bard:Jazz;Swiftstriker,Braum:Illbeats;Juggernaut,Briar:Ionic Spark;Slayer;Collab,Draven:Illbeats;Trickshot,Ekko:True Damage;Juggernaut;Prodigy,Evelynn:K/DA;Renegade,Galio:Jazz;Frontman,KSante:Heartsteel;Bodyguard,KaiSa:K/DA;Trickshot,Malzahar:Composer;Prodigy,Senna:True Damage;Hitmaker,Swain:Rock;Arcanist;Frontman,Syndra:Beach Pop;Choreographer,Tibbers:Ionic Spark;Bodyguard,Viego:Pentakill;Choreographer;Slayer,Ahri:K/DA;Choreographer,Alistar:Country,Alune:Heartsteel;Manager;Prodigy,Aurora:Ionic Spark;Renegade,Garen:Synthwave;Choreographer,Graves:Beach Pop;Renegade,Jhin:Classical;Encore,Jinx:Ionic Spark;Hitmaker,Kayle:Pentakill;Swiftstriker,Leona:K/DA;Bodyguard;Manager,Locke:Rock;Swiftstriker,Mel:R&B;Arcanist,Shyvana:Ionic Spark;Frontman,Thresh:Classical;Frontman,Vayne:Rock;Trickshot,Wukong:Gu Feng,Xayah:Gu Feng;Hitmaker,Yasuo:True Damage;Slayer,Yone:Heartsteel;Slayer,Yorick:Pentakill;Juggernaut,Yuumi:Illbeats;Encore;Collab,Zac:Beach Pop;Juggernaut,Akali:K/DA,Aphelios:Heartsteel,Gwen:Ionic Spark;Melodic Heart,Janna:Gu Feng;Windblessed;Prodigy,LeeSin:Gu Feng,MissFortune:8-Bit;Hitmaker,Mordekaiser:Pentakill,Mundo:Record Mogul;Manager,Nidalee:Mariachi;Choreographer,NunuWillump:Disco;Frontman,Pyke:Rock;Renegade,Rell:R&B;Beat Master,Taliyah:Beach Pop;Encore,Teemo:Hyperpop;Hype Man,TwistedFate:Tango;Trickshot,Vi:EDM;Juggernaut,Vladimir:Classical;Arcanist,Zeri:Goth;Swiftstriker,Baron:One Monster Band,Rakan:Boy Band;Choreographer,Smeech:Jazz;Slayer,Sona:Producer;Collab";
}
static NSDictionary<NSString *, NSArray<NSString *> *> *TraitMap(void) {      // tướng -> các hệ
    static NSMutableDictionary *m; if (m) return m;
    m = [NSMutableDictionary dictionary];
    for (NSString *p in [TraitStr() componentsSeparatedByString:@","]) {
        NSArray *kv = [p componentsSeparatedByString:@":"]; if (kv.count == 2) m[kv[0]] = [kv[1] componentsSeparatedByString:@";"];
    }
    return m;
}
static NSDictionary<NSString *, NSArray<NSString *> *> *TraitChamps(void) {   // hệ -> tướng (xếp theo giá, tên)
    static NSMutableDictionary *r; if (r) return r;
    r = [NSMutableDictionary dictionary];
    for (NSString *n in TraitMap()) for (NSString *t in TraitMap()[n]) {
        NSMutableArray *a = r[t]; if (!a) r[t] = a = [NSMutableArray array]; [a addObject:n];
    }
    for (NSString *t in r.allKeys) {
        r[t] = [r[t] sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
            int ca = CostMap(@"19")[a].intValue, cb = CostMap(@"19")[b].intValue;
            if (ca != cb) return ca < cb ? NSOrderedAscending : NSOrderedDescending;
            return [a compare:b];
        }];
    }
    return r;
}
static NSArray<NSString *> *TraitNames(void) {                                  // hệ nhiều tướng nhất lên đầu
    return [TraitChamps().allKeys sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        NSUInteger ca = TraitChamps()[a].count, cb = TraitChamps()[b].count;
        if (ca != cb) return ca > cb ? NSOrderedAscending : NSOrderedDescending;
        return [a compare:b];
    }];
}
static NSString *TraitVN(NSString *t) {                                         // tên hiển thị tiếng Việt (khoá vẫn là tên tiếng Anh)
    static NSDictionary *d;
    if (!d) d = @{
        @"True Damage": @"True Damage", @"Ionic Spark": @"Tia Lửa Ion", @"Classical": @"Cổ Điển", @"Slayer": @"Sát Thủ",
        @"Bodyguard": @"Vệ Sĩ", @"Frontman": @"Ca Sĩ Chính", @"Encore": @"Diễn Lại", @"Prodigy": @"Phi Thường", @"Juggernaut": @"Dũng Sĩ",
        @"Collab": @"Collab", @"Beach Pop": @"Pop Bãi Biển", @"Arcanist": @"Pháp Sư", @"Swiftstriker": @"Tốc Kích", @"Hitmaker": @"Hitmaker",
        @"Choreographer": @"Biên Đạo", @"Renegade": @"Nổi Loạn", @"Trickshot": @"Xạ Thuật Sư", @"Country": @"Đồng Quê", @"Manager": @"Quản Lý",
        @"Gu Feng": @"Cổ Phong", @"Composer": @"Nhạc Sĩ", @"One Monster Band": @"Ban Nhạc Quái Vật", @"Boy Band": @"Nhóm Nam",
        @"Producer": @"Nhà Sản Xuất", @"Record Mogul": @"Ông Trùm Thu Âm", @"Melodic Heart": @"Trái Tim Giai Điệu", @"Windblessed": @"Phong Ân",
        @"Beat Master": @"Bậc Thầy Nhịp Điệu", @"Hype Man": @"Người Khuấy Động", @"Rock": @"Rock", @"Jazz": @"Jazz", @"Indie": @"Indie",
        @"Goth": @"Goth", @"Emo": @"Emo", @"EDM": @"EDM", @"R&B": @"R&B", @"K/DA": @"K/DA", @"Pentakill": @"Pentakill", @"Heartsteel": @"Heartsteel",
        @"Hyperpop": @"Hyperpop", @"Illbeats": @"Illbeats", @"Synthwave": @"Synthwave", @"8-Bit": @"8-Bit", @"Mariachi": @"Mariachi",
        @"Disco": @"Disco", @"Tango": @"Tango"};
    return d[t] ?: t;
}
static BOOL TraitAllOn(NSString *t) {
    for (NSString *n in TraitChamps()[t]) if (![gChamps containsObject:n]) return NO;
    return YES;
}
// Bật cả hệ (thêm toàn bộ tướng của hệ); nếu đã đủ thì bỏ cả hệ
static void ToggleTrait(NSString *t) {
    NSArray *cs = TraitChamps()[t]; NSMutableArray *m = [gChamps mutableCopy] ?: [NSMutableArray array];
    if (TraitAllOn(t)) [m removeObjectsInArray:cs];
    else for (NSString *n in cs) if (![m containsObject:n]) [m addObject:n];
    gChamps = m; gScanGen++; SaveSoon(); ReloadPage(1);
}
// Đổi chữ OCR thành tên tướng (cho phép sai 1-2 ký tự với tên dài; tên ngắn phải khớp hoàn toàn)
static NSString *champFromText(NSString *txt) {
    static NSString *seasonFor; static std::vector<std::pair<std::string, NSString *>> names;
    if (![seasonFor isEqualToString:gSeason]) {
        seasonFor = gSeason; names.clear();
        for (NSString *k in CostMap(gSeason).allKeys) {
            names.push_back({normName(k), k});
            if ([k isEqualToString:@"Mundo"]) names.push_back({"drmundo", k});          // thẻ ghi "Dr. Mundo"
            if ([k isEqualToString:@"Baron"]) names.push_back({"baronnashor", k});      // thẻ ghi "Baron Nashor"
        }
    }
    std::string n = normName(txt); if (n.size() < 2) return nil;
    NSString *best = nil; int bd = 99; size_t bl = 0; bool tie = false;
    for (auto &p : names) {
        bool has = p.first.size() >= 4 && n.find(p.first) != std::string::npos;      // chuỗi đọc được chứa nguyên tên
        int d = has ? 0 : lev(n, p.first); size_t l = p.first.size();
        if (d < bd || (d == bd && has && l > bl)) { bd = d; best = p.second; bl = l; tie = false; }
        else if (d == bd && ![p.second isEqualToString:best]) tie = true;
    }
    int lim = bl >= 8 ? 2 : (bl >= 5 ? 1 : 0);
    return (best && bd <= lim && !tie) ? best : nil;
}
static UIColor *CostColor(int c) {
    switch (c) { case 1: return HEX(0x9aa4b2); case 2: return HEX(0x3ec16b); case 3: return HEX(0x3b8fe6); case 4: return HEX(0xb05ce6);
                 case 5: return HEX(0xe8b84a); case 6: return HEX(0xf0813e); case 7: return HEX(0xe24b4a); default: return HEX(0x8b94a7); }
}
static UIButton *Chip(NSString *name, int cost, BOOL on, void (^act)(void)) {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom]; UIColor *c = CostColor(cost);
    [b setTitle:name forState:UIControlStateNormal]; [b setTitleColor:on ? HEX(0x141a26) : c forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:10 weight:UIFontWeightMedium];
    b.layer.cornerRadius = 7; b.layer.borderWidth = 1; b.layer.borderColor = c.CGColor; b.backgroundColor = on ? c : UIColor.clearColor; b.layer.shouldRasterize = YES; b.layer.rasterizationScale = UIScreen.mainScreen.scale;
    b.contentEdgeInsets = UIEdgeInsetsMake(3, 7, 3, 7); [b sizeToFit];
    [b addAction:[UIAction actionWithHandler:^(UIAction *a) { act(); }] forControlEvents:UIControlEventTouchUpInside];
    return b;
}
// View tự xuống dòng cho các chip
@interface ATFlow : UIView
@property (nonatomic) CGFloat h;
@end
@implementation ATFlow
- (CGSize)intrinsicContentSize { return CGSizeMake(UIViewNoIntrinsicMetric, MAX(self.h, 1)); }
- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat W = self.bounds.size.width; if (W <= 0) return;
    CGFloat x = 0, y = 0, rh = 0, gap = 4;
    for (UIView *v in self.subviews) {
        CGSize s = v.frame.size; if (s.width < 1 || s.height < 1) s = [v sizeThatFits:CGSizeMake(W, 100)];
        if (x > 0 && x + s.width > W) { x = 0; y += rh + gap; rh = 0; }
        v.frame = CGRectMake(x, y, s.width, s.height); x += s.width + gap; rh = MAX(rh, s.height);
    }
    CGFloat nh = y + rh;
    if (fabs(nh - self.h) > 0.5) { self.h = nh; [self invalidateIntrinsicContentSize]; }
}
@end

// ---------- bố cục & tiện ích ----------
static void ApplyLayout(CGFloat W, CGFloat H) {
    gW = W; gH = H;
    CGRect f = gOverlay.frame; f.size = CGSizeMake(W, H); gOverlay.frame = f;
    gPanel.frame = CGRectMake(0, 0, W, H); gHeader.frame = CGRectMake(0, 0, W, 34);
    gChipGold.frame = CGRectMake(W - 222, 6, 62, 22); gChipRoll.frame = CGRectMake(W - 156, 6, 54, 22); gChipBuy.frame = CGRectMake(W - 98, 6, 58, 22);
    gMinBtn.frame = CGRectMake(W - 36, 6, 28, 22); gFold.frame = CGRectMake(6, H - 36, 76, 28);
    gContent.frame = CGRectMake(88, 38, W - 94, H - 44);
    gToast.frame = CGRectMake(8, gContent.bounds.size.height - 26, gContent.bounds.size.width - 16, 22);
}
static void ToggleExpand(void) {
    gExpanded = !gExpanded; CGRect f = gOverlay.frame;
    if (gExpanded) {
        sPrevOrigin = f.origin; CGSize s = UIScreen.mainScreen.bounds.size; f.origin = CGPointMake(12, 12); gOverlay.frame = f;
        ApplyLayout(s.width - 24, s.height - 24);
    } else { f.origin = sPrevOrigin; gOverlay.frame = f; ApplyLayout(360, 226); }
}
static void OpenURL(NSString *u, NSString *fallback) {
    [UIApplication.sharedApplication openURL:[NSURL URLWithString:u] options:@{} completionHandler:^(BOOL ok) {
        if (!ok && fallback) [UIApplication.sharedApplication openURL:[NSURL URLWithString:fallback] options:@{} completionHandler:nil];
    }];
}
static UIButton *SmallBtn(NSString *t, void (^act)(void)) {
    UIButton *b = Pill(t, HEX(0xe8b84a), act); b.contentEdgeInsets = UIEdgeInsetsMake(3, 8, 3, 8); return b;
}

// ---------- tab Auto Mua: tướng chia theo mốc vàng 1-7 ----------
static NSString *TplPath(NSString *n) { return TplFile(n); }
static BOOL HasTpl(NSString *n) {
    if (!gHasCache) gHasCache = [NSMutableDictionary new];
    NSNumber *c = gHasCache[n]; if (c) return c.boolValue;
    BOOL h = [[NSFileManager defaultManager] fileExistsAtPath:TplPath(n)] || EmbHas(n); gHasCache[n] = @(h); return h;
}
// Cắt đúng ô shop số `slot` (0..4) từ frame game hiện tại, lưu thành templates/<tên>.png
static void SaveTemplate(NSString *n, NSInteger slot) {
    if (!n.length) { Toast(@"Chọn tướng trước"); return; }
    cv::Mat m;
    if (slot < 0 || slot >= (NSInteger)gSlots.count || !grab(gSlots[slot].CGRectValue, m)) { Toast(@"Không chụp được, hãy mở cửa hàng rồi thử lại"); return; }
    cv::imwrite(TplPath(n).UTF8String, m); gTpl.erase(n.UTF8String); TplCacheDrop(n);
    Toast([NSString stringWithFormat:@"Đã lưu %@ (ô %ld)", n, (long)slot + 1]); ReloadPage(1);
}
// Ô tướng có ảnh (dùng trong danh sách chọn tướng): viền theo giá, tướng đã chọn sáng + dấu ✓, chưa chọn thì mờ
static UIButton *Tile(NSString *name, int cost, BOOL on, void (^act)(void)) {
    UIColor *c = CostColor(cost); UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom]; b.frame = CGRectMake(0, 0, 66, 42);
    UIImage *im = TplImage(name);
    if (im) [b setBackgroundImage:im forState:UIControlStateNormal]; else b.backgroundColor = HEX(0x2c364a);
    b.layer.cornerRadius = 7; b.clipsToBounds = YES; b.layer.borderWidth = on ? 2.5 : 1; b.layer.shouldRasterize = YES; b.layer.rasterizationScale = UIScreen.mainScreen.scale;
    b.layer.borderColor = (on ? c : [c colorWithAlphaComponent:0.5]).CGColor; b.alpha = on ? 1 : 0.6;
    UILabel *l = L(name, 9, UIColor.whiteColor, UIFontWeightSemibold); l.numberOfLines = 1; l.adjustsFontSizeToFitWidth = YES; l.minimumScaleFactor = 0.6;
    l.textAlignment = NSTextAlignmentCenter; l.backgroundColor = [UIColor.blackColor colorWithAlphaComponent:0.65]; l.frame = CGRectMake(0, 28, 66, 14); l.userInteractionEnabled = NO;
    [b addSubview:l];
    if (on) { UILabel *k = L(@"✓", 9, HEX(0x141a26), UIFontWeightBold); k.textAlignment = NSTextAlignmentCenter; k.backgroundColor = c; k.frame = CGRectMake(50, 0, 16, 13); k.userInteractionEnabled = NO; [b addSubview:k]; }
    [b addAction:[UIAction actionWithHandler:^(UIAction *a) { act(); }] forControlEvents:UIControlEventTouchUpInside];
    return b;
}
static NSString *gSelPic;
static NSArray<NSString *> *CollList(void) {
    NSMutableArray *r = [NSMutableArray array];
    for (NSString *f in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:CollDir() error:nil]) if ([f.pathExtension.lowercaseString isEqualToString:@"png"]) [r addObject:f];
    return [r sortedArrayUsingSelector:@selector(compare:)];
}
static void SelectNextPic(void) { NSArray *l = CollList(); gSelPic = l.count ? l.firstObject : nil; }
static void AssignPic(NSString *n) {
    NSFileManager *fm = NSFileManager.defaultManager; NSString *dst = TplPath(n);
    [fm removeItemAtPath:dst error:nil];
    if (![fm moveItemAtPath:[CollDir() stringByAppendingPathComponent:gSelPic] toPath:dst error:nil]) { Toast(@"Lỗi khi lưu ảnh"); return; }
    gTpl.erase(n.UTF8String); TplCacheDrop(n); gKnownLoaded = NO; SelectNextPic();
    Toast([NSString stringWithFormat:@"Đã đặt tên: %@", n]); ReloadPage(1);
}
static void DeletePic(void) {
    [NSFileManager.defaultManager removeItemAtPath:[CollDir() stringByAppendingPathComponent:gSelPic] error:nil];
    gKnownLoaded = NO; SelectNextPic(); ReloadPage(1);
}
static void ToggleChamp(NSString *n) {
    NSMutableArray *m = [gChamps mutableCopy] ?: [NSMutableArray array];
    if ([m containsObject:n]) [m removeObject:n]; else [m addObject:n];
    gChamps = m; gScanGen++; SaveSoon(); ReloadPage(1);
}
static UIView *BuildBuyPage(void) {
    BOOL naming = gSaveMode && gSelPic.length;
    BOOL showAll = gPick || naming;
    NSMutableArray *items = [NSMutableArray arrayWithObjects:
        RowSwitch(@"Tự Mua", @"Tự mua tướng khớp trong cửa hàng", gBuyOn, ^(BOOL on) { gBuyOn = on; }),
        RowSwitch(@"Nhận diện bằng tên (OCR)", @"Đọc tên tướng trên thẻ, không cần ảnh mẫu. Tắt để so ảnh mẫu.", gMatchName, ^(BOOL on) { gMatchName = on; for (int k = 0; k < 5; k++) { gNameSig[k] = cv::Mat(); gNameLast[k] = nil; } saveConfig(); }),
        RowSlider(@"Độ khớp ảnh", 0.5, 0.9, gThreshold, @"%.2f", ^(float v) { gThreshold = v; gScanGen++; SaveSoon(); }),
        RowSlider(@"Chu kỳ quét (giây)", 0.02, 0.3, gSleep, @"%.2f", ^(float v) { gSleep = v; SaveSoon(); }), nil];
    UIStackView *hc = VStack(6); UIStackView *h = HStack(6);
    UILabel *t = L([NSString stringWithFormat:@"Tướng đang mua (%lu)", (unsigned long)gChamps.count], 13, HEX(0xf2f2f2), UIFontWeightMedium); t.numberOfLines = 1;
    [h addArrangedSubview:t];
    [h addArrangedSubview:Pill(gPick ? @"✓ Xong" : @"＋ Thêm tướng", gPick ? HEX(0x4ad6b0) : HEX(0xe8b84a), ^{ gPick = !gPick; gSaveMode = NO; ReloadPage(1); })];
    [hc addArrangedSubview:h];
    if (!gPick) {
        UIStackView *r2 = HStack(6);
        [r2 addArrangedSubview:Pill(gSaveMode ? @"✓ Xong lưu mẫu" : @"📷 Lưu ảnh mẫu", gSaveMode ? HEX(0x4ad6b0) : HEX(0xe8b84a), ^{ gSaveMode = !gSaveMode; ReloadPage(1); })];
        [r2 addArrangedSubview:[UIView new]]; [hc addArrangedSubview:r2];
    }
    if (gSaveMode) {
        if (gSelPic.length && ![NSFileManager.defaultManager fileExistsAtPath:[CollDir() stringByAppendingPathComponent:gSelPic]]) SelectNextPic();
        NSArray *pics = CollList(); if (!gSelPic.length && pics.count) gSelPic = pics.firstObject;
        int have = 0, total = 0; for (NSString *n in CostMap(gSeason).allKeys) { total++; if (HasTpl(n)) have++; }
        [hc addArrangedSubview:L([NSString stringWithFormat:@"Đã có ảnh: %d/%d tướng · %lu ảnh chờ đặt tên", have, total, (unsigned long)pics.count], 11, HEX(0xe8b84a), UIFontWeightMedium)];
        UIStackView *r3 = HStack(6);
        [r3 addArrangedSubview:Pill(gCollect ? @"⏹ Dừng thu thập" : @"▶ Tự thu thập", gCollect ? HEX(0xe24b4a) : HEX(0x4ad6b0), ^{ gCollect = !gCollect; ReloadPage(1); })];
        [r3 addArrangedSubview:[UIView new]]; [hc addArrangedSubview:r3];
        [hc addArrangedSubview:L(@"Bật Tự thu thập rồi vào cửa hàng, lăn nhiều lần (có thể bật Tự Lăn ở tab Tự Lăn). Mọi thẻ tướng mới được lưu vào đây, rồi bạn chạm ảnh và chạm tên tướng để đặt tên.", 9, HEX(0x8b94a7), UIFontWeightRegular)];
        if (pics.count) {
            ATFlow *tf = [ATFlow new];
            for (NSString *f in [pics subarrayWithRange:NSMakeRange(0, MIN(pics.count, 48u))]) {
                UIButton *tb = [UIButton buttonWithType:UIButtonTypeCustom]; tb.frame = CGRectMake(0, 0, 50, 38);
                [tb setBackgroundImage:[UIImage imageWithContentsOfFile:[CollDir() stringByAppendingPathComponent:f]] forState:UIControlStateNormal];
                BOOL sel = [f isEqualToString:gSelPic]; tb.layer.cornerRadius = 6; tb.clipsToBounds = YES;
                tb.layer.borderWidth = sel ? 2 : 0.5; tb.layer.borderColor = (sel ? HEX(0xe8b84a) : HEX(0x2c364a)).CGColor;
                [tb addAction:[UIAction actionWithHandler:^(UIAction *a) { gSelPic = f; ReloadPage(1); }] forControlEvents:UIControlEventTouchUpInside];
                [tf addSubview:tb];
            }
            [hc addArrangedSubview:tf];
            UIStackView *r4 = HStack(6);
            [r4 addArrangedSubview:Pill(@"Xoá ảnh đang chọn", HEX(0xe24b4a), ^{ DeletePic(); })];
            [r4 addArrangedSubview:[UIView new]]; [hc addArrangedSubview:r4];
            [hc addArrangedSubview:L(@"Ảnh viền vàng đang được chọn. Chạm tên tướng ở dưới để đặt tên cho ảnh đó (tướng đã có ảnh được tô đậm).", 9, HEX(0x8b94a7), UIFontWeightRegular)];
        }
        [hc addArrangedSubview:L(@"Hoặc lưu thủ công: chạm tên tướng (khi chưa chọn ảnh), rồi bấm số ô cửa hàng đang chứa tướng đó.", 9, HEX(0x8b94a7), UIFontWeightRegular)];
        [hc addArrangedSubview:L(gSaveFor.length ? [@"Đang lưu cho: " stringByAppendingString:gSaveFor] : @"Chưa chọn tướng", 11, HEX(0xe8b84a), UIFontWeightMedium)];
        UIStackView *sr = HStack(4);
        for (NSInteger k = 0; k < 5; k++) [sr addArrangedSubview:Pill([NSString stringWithFormat:@"Ô %ld", (long)k + 1], HEX(0x4ad6b0), ^{ SaveTemplate(gSaveFor, k); })];
        [hc addArrangedSubview:sr];
    }
    if (showAll) {
        UISegmentedControl *sg = [[UISegmentedControl alloc] initWithItems:@[@"Mùa 19", @"Mùa 17", @"Mùa 16", @"Mùa 4.5"]];
        NSArray *vals = @[@"19", @"17", @"16", @"4.5"]; sg.selectedSegmentIndex = MAX(0, (NSInteger)[vals indexOfObject:gSeason]);
        sg.selectedSegmentTintColor = HEX(0xe8b84a);
        [sg setTitleTextAttributes:@{NSForegroundColorAttributeName: HEX(0x141a26)} forState:UIControlStateSelected];
        [sg setTitleTextAttributes:@{NSForegroundColorAttributeName: HEX(0xf2f2f2)} forState:UIControlStateNormal];
        __weak UISegmentedControl *wsg = sg;
        [sg addAction:[UIAction actionWithHandler:^(UIAction *a) { gSeason = vals[wsg.selectedSegmentIndex]; saveConfig(); ReloadPage(1); }] forControlEvents:UIControlEventValueChanged];
        [hc addArrangedSubview:sg];
        if (gPick) [hc addArrangedSubview:L(@"Chạm ảnh tướng để thêm hoặc bỏ (tướng sáng viền là đang mua).", 9, HEX(0x8b94a7), UIFontWeightRegular)];
        if (gPick && [gSeason isEqualToString:@"19"]) {
            [hc addArrangedSubview:L(@"Thêm cả hệ (chạm lần nữa để bỏ cả hệ):", 10, HEX(0xe8b84a), UIFontWeightMedium)];
            ATFlow *trf = [ATFlow new];
            for (NSString *t in TraitNames()) {
                NSString *ttl = [NSString stringWithFormat:@"%@ %lu", TraitVN(t), (unsigned long)TraitChamps()[t].count];
                [trf addSubview:Chip(ttl, 0, TraitAllOn(t), ^{ ToggleTrait(t); })];
            }
            [hc addArrangedSubview:trf];
        }
    } else if (!gChamps.count) {
        [hc addArrangedSubview:L(@"Chưa có tướng. Bấm ＋ Thêm tướng để chọn.", 10, HEX(0x8b94a7), UIFontWeightRegular)];
    }
    [items addObject:Card(hc)];

    NSMutableDictionary<NSNumber *, NSMutableArray *> *by = [NSMutableDictionary dictionary];
    if (showAll) {
        for (NSString *n in [CostMap(gSeason).allKeys sortedArrayUsingSelector:@selector(compare:)]) {
            NSNumber *c = CostMap(gSeason)[n]; if (!by[c]) by[c] = [NSMutableArray array]; [by[c] addObject:n];
        }
    } else {
        for (NSString *n in gChamps) { NSNumber *c = @(CostOf(n)); if (!by[c]) by[c] = [NSMutableArray array]; [by[c] addObject:n]; }
    }
    for (int cost = 1; cost <= 8; cost++) {
        int key = cost == 8 ? 0 : cost;                       // 8 = nhóm "Khác" (không rõ giá)
        NSArray *arr = by[@(key)]; if (!arr.count) continue;
        int sel = 0; for (NSString *n in arr) if (naming ? HasTpl(n) : [gChamps containsObject:n]) sel++;
        NSString *title = key ? [NSString stringWithFormat:@"%d vàng", key] : @"Khác";
        NSString *cnt = showAll ? [NSString stringWithFormat:@"  %d/%lu", sel, (unsigned long)arr.count] : [NSString stringWithFormat:@"  %lu", (unsigned long)arr.count];
        UILabel *lb = L([title stringByAppendingString:cnt], 11, CostColor(key), UIFontWeightMedium); lb.numberOfLines = 1;
        ATFlow *fl = [ATFlow new];
        for (NSString *n in arr) {
            BOOL on = gSaveMode ? (naming ? HasTpl(n) : [n isEqualToString:gSaveFor]) : [gChamps containsObject:n];
            void (^tap)(void) = ^{ if (naming) AssignPic(n); else if (gSaveMode) { gSaveFor = n; ReloadPage(1); } else ToggleChamp(n); };
            UIButton *cb = (!gSaveMode && HasTpl(n)) ? Tile(n, key, on, tap) : Chip(n, key, on, tap);   // có ảnh thì hiện ảnh tướng
            [fl addSubview:cb];
        }
        UIStackView *sc = VStack(5); [sc addArrangedSubview:lb]; [sc addArrangedSubview:fl];
        [items addObject:Card(sc)];
    }
    return PageWith(items);
}

// ---------- tab Đội Hình: MetaTFT ngay trong menu ----------
static UIView *BuildTeamPage(void) {
    if (!gTeamPage) {
        gTeamPage = [[UIView alloc] initWithFrame:gContent.bounds]; gTeamPage.clipsToBounds = YES;
        CGFloat pw = gContent.bounds.size.width, ph = gContent.bounds.size.height;
        UIStackView *bar = HStack(5); bar.frame = CGRectMake(0, 0, pw, 28); bar.autoresizingMask = UIViewAutoresizingFlexibleWidth;
        UISegmentedControl *sg = [[UISegmentedControl alloc] initWithItems:@[@"MetaTFT", @"Mẫu", @"Hệ"]]; sg.selectedSegmentIndex = 0;
        sg.selectedSegmentTintColor = HEX(0xe8b84a);
        [sg setTitleTextAttributes:@{NSForegroundColorAttributeName: HEX(0x141a26), NSFontAttributeName: [UIFont systemFontOfSize:11 weight:UIFontWeightMedium]} forState:UIControlStateSelected];
        [sg setTitleTextAttributes:@{NSForegroundColorAttributeName: HEX(0xf2f2f2), NSFontAttributeName: [UIFont systemFontOfSize:11]} forState:UIControlStateNormal];
        [sg.widthAnchor constraintEqualToConstant:170].active = YES;
        __weak UISegmentedControl *wsg = sg;
        [sg addAction:[UIAction actionWithHandler:^(UIAction *a) {
            gTeamMode = wsg.selectedSegmentIndex; gWeb.hidden = gTeamMode != 0; gTeamList.hidden = gTeamMode != 1; gTraitList.hidden = gTeamMode != 2;
        }] forControlEvents:UIControlEventValueChanged];
        [bar addArrangedSubview:sg]; [bar addArrangedSubview:[UIView new]];
        [bar addArrangedSubview:SmallBtn(@"‹", ^{ if (gWeb.canGoBack) [gWeb goBack]; })];
        [bar addArrangedSubview:SmallBtn(@"↻", ^{ [gWeb reload]; })];
        [bar addArrangedSubview:SmallBtn(@"⤢", ^{ ToggleExpand(); })];
        [gTeamPage addSubview:bar];
        WKWebViewConfiguration *cfg = [WKWebViewConfiguration new];
        gWeb = [[WKWebView alloc] initWithFrame:CGRectMake(0, 32, pw, MAX(ph - 32, 100)) configuration:cfg];
        gWeb.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        gWeb.opaque = NO; gWeb.backgroundColor = HEX(0x141a26); gWeb.layer.cornerRadius = 8; gWeb.clipsToBounds = YES;
        UITapGestureRecognizer *tp = [[UITapGestureRecognizer alloc] initWithTarget:ATMenu.class action:@selector(webTap:)];
        tp.cancelsTouchesInView = NO; tp.delegate = (id<UIGestureRecognizerDelegate>)ATMenu.class; [gWeb addGestureRecognizer:tp];
        [gTeamPage addSubview:gWeb];
    }
    // danh sách đội hình mẫu (comps.json) được dựng lại mỗi lần
    [gTeamList removeFromSuperview];
    UIStackView *hd = VStack(3); UIStackView *r = HStack(6);
    UILabel *tt = L([NSString stringWithFormat:@"★ Đội Hình Mẫu (%lu)", (unsigned long)gComps.count], 13, HEX(0xe8b84a), UIFontWeightMedium); tt.numberOfLines = 1;
    [r addArrangedSubview:tt];
    [r addArrangedSubview:Pill(@"Cập nhật", HEX(0x4ad6b0), ^{ Toast(@"Đang tải…"); fetchComps(^(NSString *m) { Toast(m); Reload(); }); })];
    [hd addArrangedSubview:r];
    [hd addArrangedSubview:L(@"Chạm Chọn để thay toàn bộ danh sách Tự Mua", 10, HEX(0x8b94a7), UIFontWeightRegular)];
    NSMutableArray *items = [NSMutableArray arrayWithObject:Card(hd)];
    for (NSInteger k = 0; k < (NSInteger)gComps.count; k++) [items addObject:CompCard(gComps[k], k)];
    gTeamList = PageWith(items); gTeamList.frame = CGRectMake(0, 32, gTeamPage.bounds.size.width, MAX(gTeamPage.bounds.size.height - 32, 100));
    gTeamList.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    gTeamList.hidden = gTeamMode != 1; gWeb.hidden = gTeamMode != 0;
    [gTeamPage addSubview:gTeamList];
    // danh sách theo hệ (mùa 19, dữ liệu dựng sẵn từ ảnh): mỗi hệ là một đội hình để chọn nhanh
    [gTraitList removeFromSuperview];
    UIStackView *th = VStack(3);
    [th addArrangedSubview:L([NSString stringWithFormat:@"◈ Theo Hệ · Mùa 19 (%lu)", (unsigned long)TraitNames().count], 13, HEX(0xe8b84a), UIFontWeightMedium)];
    [th addArrangedSubview:L(@"Chạm Chọn để Tự Mua toàn bộ tướng của hệ đó. Muốn trộn nhiều hệ: tab Tự Mua → ＋ Thêm tướng → chạm tên hệ.", 10, HEX(0x8b94a7), UIFontWeightRegular)];
    NSMutableArray *ti = [NSMutableArray arrayWithObject:Card(th)]; NSInteger ki = 0;
    for (NSString *t in TraitNames()) {
        NSArray *cs = TraitChamps()[t];
        [ti addObject:CompCard(@{@"name": [NSString stringWithFormat:@"%@ (%lu)", TraitVN(t), (unsigned long)cs.count], @"champions": cs}, ki++)];
    }
    gTraitList = PageWith(ti); gTraitList.frame = gTeamList.frame; gTraitList.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    gTraitList.hidden = gTeamMode != 2; [gTeamPage addSubview:gTraitList];
    return gTeamPage;
}

static UIView *ContactRow(NSString *name, NSString *val, void (^open)(void)) {
    UIStackView *l = VStack(1); [l addArrangedSubview:L(name, 12, HEX(0xf2f2f2), UIFontWeightMedium)];
    [l addArrangedSubview:L(val, 11, HEX(0xe8b84a), UIFontWeightRegular)];
    UIStackView *r = HStack(6); [r addArrangedSubview:l]; [r addArrangedSubview:Pill(@"Mở", HEX(0x4ad6b0), open)];
    return r;
}

static UIView *BuildPage(NSInteger i) {
    if (i == 0) {
        BOOL have = rerollTplReady();
        UIStackView *rc = VStack(6);
        [rc addArrangedSubview:L(@"Ảnh nút làm mới", 13, HEX(0xf2f2f2), UIFontWeightMedium)];
        [rc addArrangedSubview:L(have ? @"Đã có ảnh nút (reroll_btn.png)." : @"Chưa có ảnh nút. Mở cửa hàng, rồi bấm Lưu nút làm mới để chụp vùng rerollROI trong cấu hình.", 10, have ? HEX(0x4ad6b0) : HEX(0x8b94a7), UIFontWeightRegular)];
        UIStackView *rb = HStack(6);
        [rb addArrangedSubview:Pill(@"📷 Lưu nút làm mới", HEX(0xe8b84a), ^{ Toast(saveRerollTpl() ? @"Đã lưu ảnh nút làm mới" : @"Không chụp được, hãy mở cửa hàng"); ReloadPage(0); })];
        [rb addArrangedSubview:Pill(@"🔍 Dò thử", HEX(0x4ad6b0), ^{
            CGPoint q; double sc = 0;
            if (!rerollTplReady()) { Toast(@"Chưa có ảnh nút, hãy lưu trước"); return; }
            if (findReroll(&q, &sc)) {      // thấy nút: lưu luôn vị trí làm điểm bấm dự phòng
                gRerollPt = q; gCfg[@"reroll"] = @[@(q.x), @(q.y)]; saveConfig();
                Toast([NSString stringWithFormat:@"Thấy nút (%.3f, %.3f) · điểm %.2f", q.x, q.y, sc]);
            } else Toast([NSString stringWithFormat:@"Không thấy nút (điểm %.2f)", sc]);
        })];
        [rb addArrangedSubview:[UIView new]]; [rc addArrangedSubview:rb];
        UIStackView *ac = VStack(6);
        [ac addArrangedSubview:L(@"Ước lượng của AI", 13, HEX(0xf2f2f2), UIFontWeightMedium)];
        gAILabel = L(gAI ? (gAIInfo.length ? gAIInfo : @"Đang đọc...") : @"AI đang tắt", 10, HEX(0x8b94a7), UIFontWeightRegular); gAILabel.numberOfLines = 3; [ac addArrangedSubview:gAILabel];
        UIStackView *ab = HStack(6);
        [ab addArrangedSubview:Pill(@"🔍 Dò HUD", HEX(0x4ad6b0), ^{ Toast(AIProbe()); })]; [ab addArrangedSubview:[UIView new]]; [ac addArrangedSubview:ab];
        return PageWith(@[
            RowSwitch(@"AI xoay thông minh", @"Tự chọn mốc vàng giữ lại theo vòng, máu và ước lượng tỉ lệ thắng", gAI, ^(BOOL on) { gAI = on; gAINextSense = 0; saveConfig(); }),
            RowSlider(@"Phong cách AI (-1 an toàn, +1 liều)", -1, 1, gAIRisk, @"%.1f", ^(float v) { gAIRisk = v; SaveSoon(); }),
            Card(ac),
            RowSwitch(@"Tự Lăn", @"Tự lăn cửa hàng liên tục", gRollOn, ^(BOOL on) { gRollOn = on; }),
            RowSwitch(@"Nhận diện nút làm mới", @"Tự tìm nút trên màn hình, không thấy nút thì không lăn", gRerollDetect, ^(BOOL on) { gRerollDetect = on; gRerollHave = NO; gRerollNextFind = 0; saveConfig(); }),
            Card(rc),
            RowSwitch(@"Tiết kiệm vàng", @"Dừng lăn khi vàng thấp hơn mốc bên dưới", gEconomy, ^(BOOL on) { gEconomy = on; saveConfig(); }),
            RowSlider(@"Mốc vàng giữ lại", 0, 100, gMinGold, @"%.0f", ^(float v) { gMinGold = (int)v; SaveSoon(); }),
            RowSlider(@"Độ trễ giữa 2 lần lăn (giây)", 0.1, 1.5, gRerollCD, @"%.2f", ^(float v) { gRerollCD = v; SaveSoon(); })]);
    }
    if (i == 1) return BuildBuyPage();
    if (i == 2) return BuildTeamPage();
    UIStackView *c = VStack(6);
    [c addArrangedSubview:L(@"Công cụ căn chỉnh", 13, HEX(0xf2f2f2), UIFontWeightMedium)];
    if (!LicDev()) [c addArrangedSubview:Pill(@"Đổi key", HEX(0xe8b84a), ^{ gLicOK = NO; gBuyOn = NO; gRollOn = NO; LicShowLock(@"Nhập key mới"); })];
    [c addArrangedSubview:L(@"Chụp màn hình lưu toàn bộ khung hình ra Documents/AutoTFT/frame.png để chỉnh vùng cửa hàng và cắt ảnh tướng.", 10, HEX(0x8b94a7), UIFontWeightRegular)];
    UIStackView *b = HStack(8);
    [b addArrangedSubview:Pill(@"Chụp màn hình", HEX(0xe8b84a), ^{ snap(); Toast(@"Đã lưu frame.png"); })];
    [b addArrangedSubview:Pill(@"Nạp lại cấu hình", HEX(0x4ad6b0), ^{ loadConfig(); loadComps(); gTpl.clear(); gNameTpl.clear(); TplCacheClear(); gRerollTpl = cv::Mat(); gRerollHave = NO; Toast(@"Đã nạp lại"); Reload(); })];
    [b addArrangedSubview:[UIView new]];
    [c addArrangedSubview:b];
    UIStackView *ct = VStack(8);
    [ct addArrangedSubview:L(@"Thông tin liên hệ", 13, HEX(0xf2f2f2), UIFontWeightMedium)];
    [ct addArrangedSubview:ContactRow(@"Telegram", @"@spernew", ^{ OpenURL(@"tg://resolve?domain=spernew", @"https://t.me/spernew"); })];
    [ct addArrangedSubview:ContactRow(@"Zalo", @"0817058375", ^{ OpenURL(@"https://zalo.me/0817058375", nil); })];
    return PageWith(@[Card(c), Card(ct)]);
}

// ---------- màn hình nhập key (phủ lên menu cho tới khi key hợp lệ) ----------
static UIView *gLicView; static UILabel *gLicMsgL; static UITextField *gLicField;
static void LicBuildView(UIView *panel, CGFloat hdr) {
    UIView *v = [[UIView alloc] initWithFrame:CGRectMake(0, hdr, kW, kH - hdr)]; v.backgroundColor = HEX(0x141a26);
    v.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    UILabel *t = L(@"Nhập key để sử dụng", 14, HEX(0xf2f2f2), UIFontWeightSemibold); t.frame = CGRectMake(16, 12, 220, 20); [v addSubview:t];
    UITextField *tf = [[UITextField alloc] initWithFrame:CGRectMake(16, 40, 200, 34)]; gLicField = tf;
    tf.backgroundColor = HEX(0x1b2232); tf.textColor = HEX(0xf2f2f2); tf.layer.cornerRadius = 8; tf.textAlignment = NSTextAlignmentCenter;
    tf.font = [UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightMedium]; tf.autocapitalizationType = UITextAutocapitalizationTypeAllCharacters;
    tf.autocorrectionType = UITextAutocorrectionTypeNo; tf.spellCheckingType = UITextSpellCheckingTypeNo; tf.returnKeyType = UIReturnKeyDone;
    tf.attributedPlaceholder = [[NSAttributedString alloc] initWithString:@"TFT-XXXX-XXXX-XXXX" attributes:@{ NSForegroundColorAttributeName: HEX(0x56607a) }];
    tf.text = LicSaved();
    [tf addAction:[UIAction actionWithHandler:^(UIAction *a) { if (!gOverlay.isKeyWindow) [gOverlay makeKeyWindow]; }] forControlEvents:UIControlEventEditingDidBegin];
    [tf addAction:[UIAction actionWithHandler:^(UIAction *a) { [gLicField resignFirstResponder]; }] forControlEvents:UIControlEventEditingDidEndOnExit];
    [v addSubview:tf];
    UIButton *go = Pill(@"Kích hoạt", HEX(0xe8b84a), ^{
        [gLicField resignFirstResponder]; gLicMsgL.textColor = HEX(0x8b94a7); gLicMsgL.text = @"Đang kiểm tra...";
        LicVerify(gLicField.text, ^(BOOL ok, BOOL ans, NSString *m) {
            if (ok) { gLicOK = YES; LicHideLock(); Toast([@"Kích hoạt thành công. " stringByAppendingString:LicExpText()]); }
            else { gLicOK = NO; gLicMsgL.textColor = HEX(0xff6b6b); gLicMsgL.text = m; }
        });
    });
    go.frame = CGRectMake(224, 42, 100, 30); [v addSubview:go];
    gLicMsgL = L(@"", 11, HEX(0x8b94a7), UIFontWeightRegular); gLicMsgL.numberOfLines = 2; gLicMsgL.frame = CGRectMake(16, 82, 300, 32); [v addSubview:gLicMsgL];
    UILabel *ct = L(@"Mua key: Telegram @spernew · Zalo 0817058375", 10, HEX(0x8b94a7), UIFontWeightRegular); ct.frame = CGRectMake(16, 120, 320, 16); [v addSubview:ct];
    gLicView = v; [panel addSubview:v];
}
static void LicShowLock(NSString *msg) {
    if (!gLicView) return;
    gBuyOn = NO; gRollOn = NO; gLicMsgL.textColor = HEX(0xff6b6b); gLicMsgL.text = msg ?: @""; gLicView.hidden = NO;
    if (!gLicField.text.length) gLicField.text = LicSaved();
}
static void LicHideLock(void) {
    if (!gLicView) return;
    gLicView.hidden = YES; gLicMsgL.text = @"";
    if (gOverlay.isKeyWindow) for (UIWindow *w in UIApplication.sharedApplication.windows) if (w != gOverlay && !w.hidden) { [w makeKeyWindow]; break; }
}

static void ShowTab(NSInteger i) {
    for (NSInteger k = 0; k < 4; k++) {
        gPages[k].hidden = (k != i); BOOL on = (k == i);
        gTabs[k].backgroundColor = on ? HEX(0x262f44) : UIColor.clearColor;
        [gTabs[k] setTitleColor:on ? HEX(0xf2f2f2) : HEX(0x8b94a7) forState:UIControlStateNormal];
    }
    if (i == 2) {
        if (!gWebLoaded && gWeb) { gWebLoaded = YES; [gWeb loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:@"https://www.metatft.com"]]]; }
    } else if (gOverlay.isKeyWindow) {
        for (UIWindow *w in UIApplication.sharedApplication.windows) if (w != gOverlay && !w.hidden) { [w makeKeyWindow]; break; }
    }
}
static void ReloadNow(NSInteger k) {
    UIView *old = gPages[k]; CGPoint off = CGPointZero;
    if ([old isKindOfClass:UIScrollView.class]) off = ((UIScrollView *)old).contentOffset;
    UIView *nw = BuildPage(k);
    nw.frame = gContent.bounds; nw.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight; nw.hidden = old.hidden;
    if (nw != old) { [gContent insertSubview:nw aboveSubview:old]; [old removeFromSuperview]; gPages[k] = nw; }
    if ([nw isKindOfClass:UIScrollView.class]) { [nw layoutIfNeeded]; ((UIScrollView *)nw).contentOffset = off; }
    [gContent bringSubviewToFront:gToast];
}
static BOOL gRlPending[4];
static void ReloadPage(NSInteger k) {                          // chỉ dựng lại 1 trang, gộp các lần gọi liên tiếp, làm sau khi cú chạm xử lý xong
    if (k < 0 || k > 3 || gRlPending[k]) return; gRlPending[k] = YES;
    dispatch_async(dispatch_get_main_queue(), ^{ gRlPending[k] = NO; ReloadNow(k); });
}
static void UpdateCap(void) { gCapWanted = gBuyOn || gRollOn || gCollect || (gPanel && !gPanel.hidden); }   // chỉ bật chụp khung hình khi cần
static void Reload(void) {
    for (NSInteger k = 0; k < 4; k++) {
        UIView *old = gPages[k]; CGPoint off = CGPointZero;
        if ([old isKindOfClass:UIScrollView.class]) off = ((UIScrollView *)old).contentOffset;
        UIView *nw = BuildPage(k);
        nw.frame = gContent.bounds; nw.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight; nw.hidden = old.hidden;
        if (nw != old) { [gContent insertSubview:nw aboveSubview:old]; [old removeFromSuperview]; gPages[k] = nw; }
        if ([nw isKindOfClass:UIScrollView.class]) { [nw layoutIfNeeded]; ((UIScrollView *)nw).contentOffset = off; }
    }
    [gContent bringSubviewToFront:gToast];
}

@implementation ATMenu
static CGPoint sStartOrigin, sStartScreen;
+ (void)pan:(UIPanGestureRecognizer *)g {
    CGPoint loc = [g locationInView:nil], o = gOverlay.frame.origin, scr = CGPointMake(o.x + loc.x, o.y + loc.y);
    if (g.state == UIGestureRecognizerStateBegan) { sStartOrigin = o; sStartScreen = scr; return; }
    CGRect f = gOverlay.frame; f.origin = CGPointMake(sStartOrigin.x + scr.x - sStartScreen.x, sStartOrigin.y + scr.y - sStartScreen.y);
    gOverlay.frame = f;
}
+ (void)collapse:(BOOL)c {
    CGRect f = gOverlay.frame; f.size = c ? CGSizeMake(40, 40) : CGSizeMake(kW, kH); gOverlay.frame = f;
    gPanel.hidden = c; gBubble.hidden = !c; UpdateCap();
    if (c && gOverlay.isKeyWindow) for (UIWindow *w in UIApplication.sharedApplication.windows) if (w != gOverlay && !w.hidden) { [w makeKeyWindow]; break; }
}
+ (void)webTap:(UITapGestureRecognizer *)g { if (!gOverlay.isKeyWindow) [gOverlay makeKeyWindow]; }
+ (BOOL)gestureRecognizer:(UIGestureRecognizer *)a shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)b { return YES; }
+ (UIButton *)tab:(NSString *)t y:(CGFloat)y idx:(NSInteger)i {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom]; b.frame = CGRectMake(6, y, 76, 30);
    [b setTitle:t forState:UIControlStateNormal]; b.titleLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
    b.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft; b.contentEdgeInsets = UIEdgeInsetsMake(0, 10, 0, 0); b.layer.cornerRadius = 8;
    [b addAction:[UIAction actionWithHandler:^(UIAction *a) { ShowTab(i); }] forControlEvents:UIControlEventTouchUpInside];
    return b;
}
+ (UILabel *)chip:(CGRect)f color:(UIColor *)c {
    UILabel *l = L(@"", 10, c, UIFontWeightMedium); l.frame = f; l.textAlignment = NSTextAlignmentCenter; l.numberOfLines = 1;
    l.backgroundColor = HEX(0x1b2232); l.layer.cornerRadius = 8; l.clipsToBounds = YES; return l;
}
+ (void)setup {
    UIWindowScene *sc = nil;
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) if ([s isKindOfClass:UIWindowScene.class]) { sc = (UIWindowScene *)s; break; }
    gOverlay = sc ? [[UIWindow alloc] initWithWindowScene:sc] : [[UIWindow alloc] init];
    gOverlay.windowLevel = UIWindowLevelAlert + 100; gOverlay.backgroundColor = UIColor.clearColor;
    UIViewController *vc = [UIViewController new]; vc.view.backgroundColor = UIColor.clearColor; gOverlay.rootViewController = vc;
    gOverlay.frame = CGRectMake(24, 12, kW, kH);

    gPanel = [[UIView alloc] initWithFrame:CGRectMake(0, 0, kW, kH)];
    gPanel.backgroundColor = [HEX(0x141a26) colorWithAlphaComponent:0.96]; gPanel.layer.cornerRadius = 14;
    gPanel.layer.borderWidth = 0.5; gPanel.layer.borderColor = HEX(0x2c364a).CGColor; gPanel.clipsToBounds = YES;
    [vc.view addSubview:gPanel];

    gHeader = [[UIView alloc] initWithFrame:CGRectMake(0, 0, kW, 34)];
    [gHeader addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(pan:)]];
    [gPanel addSubview:gHeader];
    UILabel *title = L(@"AutoTFT", 14, HEX(0xf2f2f2), UIFontWeightSemibold); title.frame = CGRectMake(36, 7, 98, 20); [gHeader addSubview:title];
    UIImage *logo = TplImage(@"_logo");
    if (logo) {
        UIImageView *lv = [[UIImageView alloc] initWithImage:logo]; lv.frame = CGRectMake(10, 6, 22, 22); lv.contentMode = UIViewContentModeScaleAspectFill;
        lv.clipsToBounds = YES; lv.layer.cornerRadius = 11; lv.layer.borderWidth = 1; lv.layer.borderColor = HEX(0xe8b84a).CGColor; [gHeader addSubview:lv];
    }
    gChipGold = [self chip:CGRectMake(138, 6, 62, 22) color:HEX(0xe8b84a)];
    gChipRoll = [self chip:CGRectMake(204, 6, 54, 22) color:HEX(0xf2f2f2)];
    gChipBuy  = [self chip:CGRectMake(262, 6, 58, 22) color:HEX(0x4ad6b0)];
    for (UIView *v in @[gChipGold, gChipRoll, gChipBuy]) [gHeader addSubview:v];
    UIButton *mn = gMinBtn = Pill(@"–", HEX(0x8b94a7), ^{ [ATMenu collapse:YES]; }); mn.frame = CGRectMake(kW - 36, 6, 28, 22); mn.contentEdgeInsets = UIEdgeInsetsZero;
    [gHeader addSubview:mn];

    NSArray *names = @[@"⚡ Tự Lăn", @"◈ Tự Mua", @"★ Đội Hình", @"⚙ Cài Đặt"]; NSMutableArray *tabs = [NSMutableArray array];
    for (NSInteger i = 0; i < 4; i++) { UIButton *b = [self tab:names[i] y:40 + i * 34 idx:i]; [gPanel addSubview:b]; [tabs addObject:b]; }
    gTabs = tabs;
    UIButton *tg = [UIButton buttonWithType:UIButtonTypeCustom]; tg.frame = CGRectMake(6, kH - 36, 76, 28);
    [tg setTitle:@"Thu gọn" forState:UIControlStateNormal]; [tg setTitleColor:HEX(0xf2f2f2) forState:UIControlStateNormal];
    tg.titleLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium]; tg.backgroundColor = HEX(0x1b2232); tg.layer.cornerRadius = 8;
    [tg addAction:[UIAction actionWithHandler:^(UIAction *a) { [ATMenu collapse:YES]; }] forControlEvents:UIControlEventTouchUpInside];
    gFold = tg; [gPanel addSubview:tg];

    gContent = [[UIView alloc] initWithFrame:CGRectMake(88, 38, kW - 94, kH - 44)]; gContent.clipsToBounds = YES; [gPanel addSubview:gContent];
    gPages = [NSMutableArray array];
    for (NSInteger k = 0; k < 4; k++) { UIView *p = BuildPage(k); p.frame = gContent.bounds; p.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight; [gContent addSubview:p]; [gPages addObject:p]; }
    gToast = L(@"", 11, HEX(0x141a26), UIFontWeightMedium); gToast.numberOfLines = 1; gToast.backgroundColor = HEX(0xe8b84a);
    gToast.layer.cornerRadius = 8; gToast.clipsToBounds = YES; gToast.hidden = YES; gToast.frame = CGRectMake(8, gContent.bounds.size.height - 26, gContent.bounds.size.width - 16, 22);
    gToast.textAlignment = NSTextAlignmentCenter; [gContent addSubview:gToast];
    ShowTab(1);
    if (!LicDev()) LicBuildView(gPanel, 34);          // phủ màn hình nhập key cho tới khi key hợp lệ

    gBubble = [UIButton buttonWithType:UIButtonTypeCustom]; gBubble.frame = CGRectMake(0, 0, 40, 40); gBubble.hidden = YES;
    gBubble.backgroundColor = HEX(0xe8b84a); gBubble.layer.cornerRadius = 20; gBubble.clipsToBounds = YES;
    UIImage *bl = TplImage(@"_logo");
    if (bl) { [gBubble setBackgroundImage:bl forState:UIControlStateNormal]; gBubble.layer.borderWidth = 2; gBubble.layer.borderColor = HEX(0xe8b84a).CGColor; }   // logo menu khi thu gọn
    else { [gBubble setTitle:@"T" forState:UIControlStateNormal]; [gBubble setTitleColor:HEX(0x141a26) forState:UIControlStateNormal]; gBubble.titleLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightBold]; }
    [gBubble addAction:[UIAction actionWithHandler:^(UIAction *a) { [ATMenu collapse:NO]; }] forControlEvents:UIControlEventTouchUpInside];
    [gBubble addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(pan:)]];
    [vc.view addSubview:gBubble];

    gOverlay.hidden = NO;       // không makeKey để không cướp focus của game
    [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *t) {
        UpdateCap();
        if (gPanel.hidden) return;                                                  // đang thu gọn thì khỏi cập nhật nhãn
        NSString *a = gGold >= 0 ? [NSString stringWithFormat:@"Vàng: %d", gGold] : @"Vàng: --", *b = [NSString stringWithFormat:@"Lăn: %d", gRolls], *c = [NSString stringWithFormat:@"Mua: %d", gBuys];
        if (![gChipGold.text isEqualToString:a]) gChipGold.text = a;
        if (![gChipRoll.text isEqualToString:b]) gChipRoll.text = b;
        if (![gChipBuy.text isEqualToString:c]) gChipBuy.text = c;
        if (gAILabel) { NSString *t = gAI ? (gAIInfo.length ? gAIInfo : @"Đang đọc...") : @"AI đang tắt"; if (![gAILabel.text isEqualToString:t]) gAILabel.text = t; }
    }];
}
@end

__attribute__((constructor)) static void init(void) {
    gLock = [NSObject new];
    cv::setNumThreads(1);                       // OpenCV không chiếm hết nhân CPU của game
    Method m = class_getInstanceMethod(CAMetalLayer.class, @selector(nextDrawable));
    if (m) gOrigNext = method_setImplementation(m, (IMP)swz_nextDrawable);   // không có Metal thì thôi, không văng
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        @try { loadConfig(); loadComps(); [ATMenu setup]; LicStart(); }
        @catch (NSException *e) { NSLog(@"[AutoTFT] setup lỗi: %@", e); return; }
        if (!gOrigNext) return;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            @try { loop(); } @catch (NSException *e) { NSLog(@"[AutoTFT] loop lỗi: %@", e); }
        });
    });
}
