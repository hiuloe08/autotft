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
#import <atomic>
#import <malloc/malloc.h>
#import <mach/mach.h>
#import "license_config.h"
#include <map>
#include <string>
#include <vector>
#include <algorithm>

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
static BOOL gAISell = NO, gAIDry = YES, gAIAuto = NO;            // tự bán tướng không cần / chế độ thử (chưa bán thật) / tự chọn đội hình
static volatile BOOL gSellNow = NO, gProbeBench = NO, gSellDue = NO;
static NSArray *gBenchPts; static CGRect gUnitNameROI; static CGPoint gSellPt;   // 9 ô kho, vùng tên tướng ở bảng thông tin, nút bán
static NSString *gAIComp = @"";
static NSString *gMetaInfo = @""; static double gMetaLast = 0; static NSArray *gBoardPts;      // thông tin đồng bộ MetaTFT, thời điểm đồng bộ, ô trên bàn cờ để đọc đội hình (mặc định trống)
// AI Coach: quét bàn đối thủ khi spectate để ước lượng tranh tướng và đưa gợi ý
static BOOL gCoach = NO; static volatile BOOL gCoachNow = NO;
static NSArray *gCoachPlayerPts, *gCoachBoardPts;
static NSMutableDictionary<NSString *, NSMutableArray *> *gOpponentBoards;
static NSString *gCoachInfo = @"";
static double gCoachNext = 0;
static UILabel *gCoachLabel;
static NSMutableArray<NSString *> *gCoachShop, *gCoachMyBoard;
// tối ưu game (tích hợp từ GameBoost)
static int gbFps = 0; static double gbScale = 1.0; static BOOL gbAdaptive = NO, gbAwake = YES, gbClean = YES, gbShowFps = NO;
static BOOL gbAuto = NO;
static std::atomic<uint64_t> gbFrames(0); static int gbFpsNow = 0;
static BOOL gbDRS = NO, gbBuf2 = NO, gbDim = NO; static volatile BOOL gbProbing = NO;
static UILabel *gTitleL, *gbStatusL;
static NSString *gGrabWhy = @"";                                  // lý do không đọc được màn hình (hiện tự động trong menu)
static NSMutableArray<NSDictionary *> *gComps;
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

static CGRect R(NSArray *a) {
    if (![a isKindOfClass:NSArray.class] || a.count < 4) return CGRectZero;
    if (![a[0] respondsToSelector:@selector(doubleValue)] || ![a[1] respondsToSelector:@selector(doubleValue)] ||
        ![a[2] respondsToSelector:@selector(doubleValue)] || ![a[3] respondsToSelector:@selector(doubleValue)]) return CGRectZero;
    double x = [a[0] doubleValue], y = [a[1] doubleValue], w = [a[2] doubleValue], h = [a[3] doubleValue];
    if (!isfinite(x) || !isfinite(y) || !isfinite(w) || !isfinite(h)) return CGRectZero;
    return CGRectMake(MAX(0.0, x), MAX(0.0, y), MAX(0.0, MIN(1.0 - x, w)), MAX(0.0, MIN(1.0 - y, h)));
}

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
    if (![c isKindOfClass:NSMutableDictionary.class]) c = [NSMutableDictionary new];
    NSDictionary *geometry = DefaultGeometry();
    if (![c[@"slots"] isKindOfClass:NSArray.class] || [(NSArray *)c[@"slots"] count] != 5) c[@"slots"] = geometry[@"slots"];
    for (NSString *k in @[@"gold", @"rerollROI", @"rerollSearch"]) if (![c[k] isKindOfClass:NSArray.class]) c[k] = geometry[k];
    if (![c[@"reroll"] isKindOfClass:NSArray.class] || [(NSArray *)c[@"reroll"] count] < 2) c[@"reroll"] = geometry[@"reroll"];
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
    gThreshold = c[@"threshold"] ? MAX(0.35, MIN(0.95, [c[@"threshold"] doubleValue])) : 0.65;
    gMargin = c[@"margin"] ? MAX(0.0, MIN(0.2, [c[@"margin"] doubleValue])) : 0.04;
    gSleep = c[@"sleep"] ? MAX(0.02, MIN(0.5, [c[@"sleep"] doubleValue])) : 0.05;
    gRerollCD = c[@"rerollCooldown"] ? MAX(0.1, MIN(2.0, [c[@"rerollCooldown"] doubleValue])) : 0.35;
    gEconomy = [c[@"economy"] boolValue]; gMinGold = [c[@"minGold"] intValue];
    gMatchName = c[@"matchName"] ? [c[@"matchName"] boolValue] : YES;
    gRerollDetect = [c[@"rerollDetect"] boolValue];
    gRerollROI = R(c[@"rerollROI"]); gRerollSearch = R(c[@"rerollSearch"]);
    NSDictionary *aiDef = @{ @"stageROI": @[@0.40, @0.010, @0.080, @0.060], @"levelROI": @[@0.045, @0.870, @0.060, @0.060], @"hpROI": @[@0.012, @0.400, @0.050, @0.050] };
    for (NSString *k in aiDef) if (!c[k]) c[k] = aiDef[k];        // vùng mặc định ước chừng, cần chỉnh theo máy (xem README)
    gStageROI = R(c[@"stageROI"]); gLevelROI = R(c[@"levelROI"]); gHpROI = R(c[@"hpROI"]);
    gAI = [c[@"ai"] boolValue]; gAIRisk = [c[@"aiRisk"] doubleValue];
    NSMutableArray *bp = [NSMutableArray array]; for (int i = 0; i < 9; i++) [bp addObject:@[@(0.16 + i * 0.073), @0.78]];
    NSDictionary *sellDef = @{ @"benchPts": bp, @"unitNameROI": @[@0.60, @0.16, @0.20, @0.06], @"sellPt": @[@0.92, @0.55] };
    for (NSString *k in sellDef) if (!c[k]) c[k] = sellDef[k];       // toạ độ mặc định ước chừng: dùng Dò kho để kiểm tra và chỉnh trong config.json
    gBenchPts = c[@"benchPts"]; gUnitNameROI = R(c[@"unitNameROI"]); gSellPt = CGPointMake([c[@"sellPt"][0] doubleValue], [c[@"sellPt"][1] doubleValue]);
    gBoardPts = [c[@"boardPts"] isKindOfClass:NSArray.class] ? c[@"boardPts"] : @[];
    gCoach = [c[@"aiCoach"] boolValue];
    NSMutableArray *playerPts = [NSMutableArray array], *coachBoardPts = [NSMutableArray array];
    for (int i = 0; i < 8; i++) [playerPts addObject:@[@0.955, @(0.105 + i * 0.095)]];
    for (int r = 0; r < 4; r++) for (int x = 0; x < 7; x++) [coachBoardPts addObject:@[@(0.24 + x * 0.09), @(0.20 + r * 0.16)]];
    gCoachPlayerPts = [c[@"coachPlayerPts"] isKindOfClass:NSArray.class] ? c[@"coachPlayerPts"] : playerPts;
    gCoachBoardPts = [c[@"coachBoardPts"] isKindOfClass:NSArray.class] ? c[@"coachBoardPts"] : coachBoardPts;
    gOpponentBoards = [NSMutableDictionary dictionary];
    gCoachShop = [NSMutableArray array]; gCoachMyBoard = [NSMutableArray array];
    gbFps = [c[@"gbFps"] intValue]; gbScale = c[@"gbScale"] ? MAX(0.5, MIN(1.0, [c[@"gbScale"] doubleValue])) : 1.0;
    gbAdaptive = c[@"gbAdaptive"] ? [c[@"gbAdaptive"] boolValue] : YES;
    gbAwake = c[@"gbAwake"] ? [c[@"gbAwake"] boolValue] : YES;
    gbClean = c[@"gbClean"] ? [c[@"gbClean"] boolValue] : YES;
    gbShowFps = [c[@"gbShowFps"] boolValue];
    gbDRS = c[@"gbDRS"] ? [c[@"gbDRS"] boolValue] : YES;
    gbBuf2 = [c[@"gbBuf2"] boolValue]; gbDim = [c[@"gbDim"] boolValue];
    gbAuto = c[@"gbAuto"] ? [c[@"gbAuto"] boolValue] : YES;
    gAISell = [c[@"aiSell"] boolValue]; gAIDry = c[@"aiSellDry"] ? [c[@"aiSellDry"] boolValue] : YES; gAIAuto = [c[@"aiAuto"] boolValue];
}

// ---------- chụp frame Metal ----------
static id<MTLTexture> gCur, gPrev;
static NSObject *gLock; static volatile BOOL gCapWanted = YES, gFlipped = NO;
static IMP gOrigNext;

static id swz_nextDrawable(CAMetalLayer *self, SEL _cmd) {
    gbFrames.fetch_add(1, std::memory_order_relaxed);                // đếm khung hình thật của game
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
    if (!t) { gGrabWhy = @"chưa có khung hình (menu đang thu gọn hoặc game chưa vẽ)"; return false; }
    MTLPixelFormat pf = t.pixelFormat;
    if (pf != MTLPixelFormatBGRA8Unorm && pf != MTLPixelFormatBGRA8Unorm_sRGB && pf != MTLPixelFormatRGBA8Unorm && pf != MTLPixelFormatRGBA8Unorm_sRGB) { gGrabWhy = @"định dạng ảnh game không hỗ trợ"; return false; }
    if (t.framebufferOnly) { gGrabWhy = @"game đang ở chế độ chỉ hiển thị (chờ vài giây rồi thử lại)"; return false; }   // getBytes/blit sẽ lỗi
    NSUInteger W = t.width, H = t.height;
    NSUInteger x = n.origin.x * W, y = n.origin.y * H, w = n.size.width * W, h = n.size.height * H;
    if (!w || !h || x + w > W || y + h > H) return false;
    cv::Mat px((int)h, (int)w, CV_8UC4);
    if (t.storageMode == MTLStorageModePrivate) {                                  // texture riêng tư: sao chép sang buffer chung rồi đọc
        static id<MTLCommandQueue> q; static id<MTLDevice> dv; if (!q || dv != t.device) { dv = t.device; q = [dv newCommandQueue]; }
        NSUInteger bpr = w * 4; id<MTLBuffer> buf = [dv newBufferWithLength:bpr * h options:MTLResourceStorageModeShared];
        if (!buf || !q) { gGrabWhy = @"không tạo được bộ đệm sao chép"; return false; }
        id<MTLCommandBuffer> cb = [q commandBuffer]; id<MTLBlitCommandEncoder> be = [cb blitCommandEncoder];
        [be copyFromTexture:t sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(x, y, 0) sourceSize:MTLSizeMake(w, h, 1) toBuffer:buf destinationOffset:0 destinationBytesPerRow:bpr destinationBytesPerImage:bpr * h];
        [be endEncoding]; [cb commit]; [cb waitUntilCompleted];
        if (cb.status != MTLCommandBufferStatusCompleted) { gGrabWhy = @"game không cho sao chép khung hình"; return false; }
        memcpy(px.data, buf.contents, bpr * h);
    } else [t getBytes:px.data bytesPerRow:px.step[0] fromRegion:MTLRegionMake2D(x, y, w, h) mipmapLevel:0];
    gGrabWhy = @"";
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
static void saveConfig(void); static void ReloadPage(NSInteger k); static void Toast(NSString *m);
static std::map<std::string, int> gOwned;                      // số bản đã mua (ước lượng, giảm khi bán)
static void AIToast(NSString *m) { dispatch_async(dispatch_get_main_queue(), ^{ Toast(m); }); }
// Chọn đội hình hợp nhất trong danh sách Mẫu (comps.json): nhiều tướng đã mua trùng + điểm meta tuỳ chọn (winRate 0..1, avgPlace) + giữ đội đang chơi
static void fetchMeta(void (^done)(NSString *msg));
static void MetaStats(NSArray<NSDictionary *> *cs, double *m, double *sd, NSString *key) {   // trung bình và độ lệch chuẩn của một chỉ số meta trên mọi đội hình
    double sum = 0, sq = 0; int n = 0; for (NSDictionary *c in cs) if (c[key]) { double v = [c[key] doubleValue]; sum += v; sq += v * v; n++; }
    *m = n ? sum / n : 0; *sd = n > 1 ? sqrt(MAX(1e-9, sq / n - *m * *m)) : 1;
}
// Chọn đội hình: điểm meta MetaTFT (hạng trung bình thấp + tỉ lệ thắng cao, chuẩn hoá z-score) + số tướng đang có trùng với đội đó + giữ đội đang chơi
static void AIPickComp(void) {
    NSArray<NSDictionary *> *comps = [gComps copy]; if (!gAIAuto || !comps.count) return;   // bản sao: luồng chính có thể nạp lại comps.json
    if (NSDate.date.timeIntervalSince1970 - gMetaLast > 6 * 3600) { gMetaLast = NSDate.date.timeIntervalSince1970; dispatch_async(dispatch_get_main_queue(), ^{ fetchMeta(^(NSString *m) { Toast(m); }); }); }   // meta cũ hơn 6 giờ: tự đồng bộ
    double ma, sa, mw, sw; MetaStats(comps, &ma, &sa, @"avgPlace"); MetaStats(comps, &mw, &sw, @"winRate");
    double metaW = gStageMaj <= 2 ? 1.5 : 1.0;                 // đầu game chưa có tướng nên tin meta nhiều hơn
    NSDictionary *best = nil; double bs = -1e9;
    for (NSDictionary *c in comps) {
        NSArray *ch = c[@"champions"]; if (ch.count < 3) continue;
        double have = 0; for (NSString *n in ch) { auto it = gOwned.find(n.UTF8String); int k = it == gOwned.end() ? 0 : it->second; if (k > 0) have += 0.5 + MIN(k, 3) / 3.0 * 0.5; }
        double sc = 10.0 * have / ch.count;
        if (c[@"avgPlace"]) sc += metaW * 1.2 * (ma - [c[@"avgPlace"] doubleValue]) / sa;
        if (c[@"winRate"]) sc += metaW * 0.6 * ([c[@"winRate"] doubleValue] - mw) / sw;
        if ([c[@"name"] isEqualToString:gAIComp]) sc += gStageMaj >= 4 ? 6.0 : 1.5;   // sang chặng 4 thì ít đổi hơn
        if (sc > bs) { bs = sc; best = c; }
    }
    if (!best || [best[@"name"] isEqualToString:gAIComp]) return;
    NSArray *ch = [best[@"champions"] copy]; NSString *nm = best[@"name"]; gAIComp = nm;
    dispatch_async(dispatch_get_main_queue(), ^{ gChamps = ch; gScanGen++; saveConfig(); ReloadPage(1); Toast([NSString stringWithFormat:@"AI chọn đội hình: %@", nm]); });
}
// Chạm từng ô kho, đọc tên trên bảng thông tin, bán tướng không nằm trong danh sách mua. probeOnly: chỉ đọc và báo, không bán.
static void AISellSweep(BOOL probeOnly) {
    if (!probeOnly && gChamps.count < 3) { AIToast(@"Chọn ít nhất 3 tướng cần mua trước khi bán"); return; }
    BOOL dry = probeOnly || gAIDry; NSMutableArray *seen = [NSMutableArray array], *sell = [NSMutableArray array]; NSString *prev = nil;
    NSUInteger benchN = MIN(gBenchPts.count, (NSUInteger)9); NSArray *allPts = [[gBenchPts subarrayWithRange:NSMakeRange(0, benchN)] arrayByAddingObjectsFromArray:gBoardPts ?: @[]];
    for (NSUInteger i = 0; i < allPts.count; i++) {
        NSArray *pt = allPts[i]; BOOL isBench = i < benchN; tapNorm(CGPointMake([pt[0] doubleValue], [pt[1] doubleValue])); usleep(350000);
        NSString *nm = champFromText(hudText(gUnitNameROI, 3, NO)); if (!nm) nm = champFromText(hudText(gUnitNameROI, 4, YES));
        if (!nm || [nm isEqualToString:prev]) { [seen addObject:@"-"]; continue; }   // ô trống / không đọc được / bảng cũ còn đó: không bán
        prev = nm; [seen addObject:nm];
        { int &k = gOwned[nm.UTF8String]; if (k < 1) k = 1; }                       // đã thấy tướng này trên bàn/kho: tính là đang có
        if (!isBench || [gChamps containsObject:nm]) continue;                       // tướng trên bàn cờ hoặc tướng cần: giữ
        [sell addObject:nm];
        if (dry) continue;
        tapNorm(gSellPt); usleep(300000);
        auto it = gOwned.find(nm.UTF8String); if (it != gOwned.end() && it->second > 0) it->second--;
    }
    AIPickComp();                                                                    // có thêm tướng thấy được: chọn lại đội hình
    if (probeOnly) AIToast([@"Kho: " stringByAppendingString:[seen componentsJoinedByString:@", "]]);
    else if (!sell.count) AIToast(@"Kho không có tướng thừa");
    else AIToast([NSString stringWithFormat:@"%@ %lu: %@", dry ? @"Sẽ bán (chế độ thử)" : @"Đã bán", (unsigned long)sell.count, [sell componentsJoinedByString:@", "]]);
}
static void AICoachReset(void) {
    [gOpponentBoards removeAllObjects];
    gCoachInfo = @"AI Coach đang chờ dữ liệu đối thủ.";
}
static NSString *AICoachBuild(void) {
    if (NSDate.date.timeIntervalSince1970 - gMetaLast > 6 * 3600) {
        gMetaLast = NSDate.date.timeIntervalSince1970;
        dispatch_async(dispatch_get_main_queue(), ^{ fetchMeta(^(NSString *m) { Toast(m); ReloadPage(0); }); });
    }
    NSMutableArray *contested = [NSMutableArray array];
    NSMutableDictionary *counts = [NSMutableDictionary dictionary];
    for (NSMutableArray *board in gOpponentBoards.allValues) {
        for (NSString *nm in board) counts[nm] = @([counts[nm] intValue] + 1);
    }
    for (NSString *nm in gChamps) {
        int n = [counts[nm] intValue];
        if (n > 0) [contested addObject:[NSString stringWithFormat:@"%@×%d", nm, n]];
    }
    NSMutableArray *shopBuys = [NSMutableArray array];
    for (NSString *nm in gCoachShop) if ([gChamps containsObject:nm] && ![shopBuys containsObject:nm]) [shopBuys addObject:nm];
    NSInteger myHave = 0;
    for (NSString *nm in gChamps) if ([gCoachMyBoard containsObject:nm]) myHave++;
    double compMetaPlace = 99, compWin = -1;
    for (NSDictionary *c in gComps) if ([c[@"name"] isEqualToString:gAIComp]) {
        if (c[@"avgPlace"]) compMetaPlace = [c[@"avgPlace"] doubleValue];
        if (c[@"winRate"]) compWin = [c[@"winRate"] doubleValue];
    }
    NSString *result = @"";
    if (!gOpponentBoards.count) {
        result = @"Chưa quét được bảng đối thủ. Trong combat, chạm Quét đối thủ để xem từng người.";
    } else {
        NSString *boardCount = [NSString stringWithFormat:@"Đã quét %lu bảng", (unsigned long)gOpponentBoards.count];
        if (contested.count) result = [NSString stringWithFormat:@"%@ · Đang tranh: %@", boardCount, [contested componentsJoinedByString:@", "]];
        else result = [NSString stringWithFormat:@"%@ · Không thấy tướng mục tiêu bị tranh nhiều", boardCount];
    }
    result = [result stringByAppendingFormat:@" · Bài mình: %lu/%lu tướng mục tiêu", (unsigned long)myHave, (unsigned long)gChamps.count];
    if (gCoachShop.count) result = [result stringByAppendingFormat:@" · Shop: %@", [gCoachShop componentsJoinedByString:@", "]];
    if (compMetaPlace < 99) result = [result stringByAppendingFormat:@" · Meta: hạng TB %.2f%@", compMetaPlace, compWin >= 0 ? [NSString stringWithFormat:@", thắng %.0f%%", compWin * 100] : @""];
    NSArray *reasons = [NSMutableArray array];
    if (shopBuys.count) [reasons addObject:[NSString stringWithFormat:@"Mua ngay: %@", [shopBuys componentsJoinedByString:@", "]]];
    else [reasons addObject:@"Shop chưa có tướng cốt lõi; giữ vàng và tìm mục tiêu thay thế"];
    if (gHp >= 0 && gHp <= 25) [reasons addObject:@"Máu thấp: ưu tiên roll vị trí/top4 thay vì giữ econ"];
    else if (gHp >= 0 && gHp >= 70) [reasons addObject:@"Máu tốt: có thể giữ econ và đi tới chốt 40–50 vàng"];
    if (gLevel > 0 && gStageMaj <= 3 && gLevel >= 7) [reasons addObject:@"Cấp cao ở đầu trận: cân giữ đội và lên 8 sớm"];
    if (contested.count) [reasons addObject:@"Ưu tiên tướng thay thế hoặc pivot nếu tranh trên 2+ bảng"];
    if (gGold >= 0 && gGold <= 20) [reasons addObject:@"Vàng thấp: tránh roll quá sâu, chốt quân/ảnh hưởng ít"];
    if (!reasons.count) [reasons addObject:@"Tiếp tục chọn tướng mạnh nhất theo đội hình; đặt carry ra sau và đưa tank chắn ô flan"];
    return [NSString stringWithFormat:@"%@\nGợi ý: %@", result, [reasons componentsJoinedByString:@" · "]];
}
static void AICoachScan(BOOL oneShot) {
    if (!gOpponentBoards) gOpponentBoards = [NSMutableDictionary dictionary];
    [gCoachShop removeAllObjects]; [gCoachMyBoard removeAllObjects];
    for (NSUInteger i = 0; i < MIN(gSlots.count, 5u); i++) {
        NSString *nm = slotName((int)i, gSlots[i].CGRectValue);
        if (nm && ![gCoachShop containsObject:nm]) [gCoachShop addObject:nm];
    }
    for (NSArray *pt in gBoardPts) {
        tapNorm(CGPointMake([pt[0] doubleValue], [pt[1] doubleValue])); usleep(220000);
        NSString *nm = champFromText(hudText(gUnitNameROI, 3, NO));
        if (!nm) nm = champFromText(hudText(gUnitNameROI, 4, YES));
        if (nm && ![gCoachMyBoard containsObject:nm]) [gCoachMyBoard addObject:nm];
    }
    for (NSArray *pt in gBenchPts) {
        tapNorm(CGPointMake([pt[0] doubleValue], [pt[1] doubleValue])); usleep(220000);
        NSString *nm = champFromText(hudText(gUnitNameROI, 3, NO));
        if (!nm) nm = champFromText(hudText(gUnitNameROI, 4, YES));
        if (nm && ![gCoachMyBoard containsObject:nm]) [gCoachMyBoard addObject:nm];
    }
    NSUInteger playerN = MIN(gCoachPlayerPts.count, (NSUInteger)8), boardN = MIN(gCoachBoardPts.count, (NSUInteger)28);
    for (NSUInteger p = 0; p < playerN; p++) {
        NSArray *pt = gCoachPlayerPts[p];
        tapNorm(CGPointMake([pt[0] doubleValue], [pt[1] doubleValue]));
        usleep(450000);
        NSMutableArray *seen = [NSMutableArray array];
        NSString *prev = nil;
        for (NSUInteger i = 0; i < boardN; i++) {
            NSArray *bp = gCoachBoardPts[i];
            tapNorm(CGPointMake([bp[0] doubleValue], [bp[1] doubleValue]));
            usleep(220000);
            NSString *nm = champFromText(hudText(gUnitNameROI, 3, NO));
            if (!nm) nm = champFromText(hudText(gUnitNameROI, 4, YES));
            if (!nm || [nm isEqualToString:prev]) continue;
            prev = nm;
            if (![seen containsObject:nm]) [seen addObject:nm];
        }
        if (seen.count) gOpponentBoards[[NSString stringWithFormat:@"Đối thủ %lu", (unsigned long)p + 1]] = seen;
        if (oneShot && p >= 2) break;
    }
    gCoachInfo = AICoachBuild();
    [gOpponentBoards writeToFile:[dir() stringByAppendingPathComponent:@"coach_opponents.plist"] atomically:YES];
    AIToast([@"AI Coach: " stringByAppendingString:gCoachInfo]);
}
struct OcrBox { std::string text; CGRect box; };                // box tỉ lệ 0..1, gốc trái-trên
static std::vector<OcrBox> ocrFrame(const cv::Mat &m) {         // đọc toàn bộ chữ trên khung hình kèm vị trí
    __block std::vector<OcrBox> out; if (m.empty()) return out;
    cv::Mat rgba; cv::cvtColor(m, rgba, cv::COLOR_BGR2RGBA);
    NSData *d = [NSData dataWithBytes:rgba.data length:rgba.total() * 4];
    CGDataProviderRef dp = CGDataProviderCreateWithCFData((__bridge CFDataRef)d); CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGImageRef img = CGImageCreate(rgba.cols, rgba.rows, 8, 32, rgba.step[0], cs, kCGImageAlphaPremultipliedLast | kCGBitmapByteOrderDefault, dp, NULL, false, kCGRenderingIntentDefault);
    VNRecognizeTextRequest *rq = [[VNRecognizeTextRequest alloc] initWithCompletionHandler:^(VNRequest *r, NSError *e) {
        for (VNRecognizedTextObservation *o in r.results) {
            NSString *t = [o topCandidates:1].firstObject.string; if (!t.length) continue; CGRect bb = o.boundingBox;
            out.push_back({ std::string(t.UTF8String), CGRectMake(bb.origin.x, 1 - bb.origin.y - bb.size.height, bb.size.width, bb.size.height) });
        }
    }];
    rq.recognitionLevel = VNRequestTextRecognitionLevelFast; rq.usesLanguageCorrection = NO; rq.minimumTextHeight = 0.012;
    [[[VNImageRequestHandler alloc] initWithCGImage:img options:@{}] performRequests:@[rq] error:nil];
    CGImageRelease(img); CGColorSpaceRelease(cs); CGDataProviderRelease(dp);
    return out;
}
static CGRect padRect(CGRect b, double dx, double dy) { return CGRectIntersection(CGRectInset(b, -dx, -dy), CGRectMake(0, 0, 1, 1)); }
static BOOL gHudStageOK = NO, gHudLvOK = NO, gHudHpOK = NO; static double gAINextFull = 0;
static void AICoachReset(void);
static void AIApplyStage(int a, int b) {
    if (a == gStageMaj && b == gStageMin) return;
    if (a < gStageMaj) { gOwned.clear(); gAIComp = @""; gHp = -1; gLevel = 0; AICoachReset(); }   // quay về chặng đầu = ván mới
    gStageMaj = a; gStageMin = b; gBuysAtStage = gBuys; gAIp = AIWinEstimate(); gAIFloor = AIFloorCalc(); AILog(); AIPickComp(); gSellDue = gAISell && a >= 2;
}
// Tự tìm vòng đấu, cấp, máu trên toàn khung hình: không cần bấm Dò, không phụ thuộc toạ độ cố định
static void AIAutoHud(void) {
    cv::Mat m; if (!grab(CGRectMake(0, 0, 1, 1), m)) return;
    std::vector<OcrBox> bx = ocrFrame(m);
    static NSRegularExpression *rs, *rl;
    if (!rs) { rs = [NSRegularExpression regularExpressionWithPattern:@"^\\s*([1-9])\\s*[-–—~:.]\\s*([1-7])\\s*$" options:0 error:nil]; rl = [NSRegularExpression regularExpressionWithPattern:@"(?i)(cấp|cap|lv|lvl|level)\\.?\\s*([0-9]{1,2})" options:0 error:nil]; }
    struct Num { int v; CGRect b; }; std::vector<Num> nums;
    for (auto &o : bx) {
        NSString *t = [NSString stringWithUTF8String:o.text.c_str()]; if (!t) continue; CGRect b = o.box; NSRange all = NSMakeRange(0, t.length);
        int a, c;
        if (b.origin.y < 0.2 && parseStage(t, &a, &c)) { AIApplyStage(a, c); gHudStageOK = YES; continue; }
        NSTextCheckingResult *mm = [rl firstMatchInString:t options:0 range:all];
        if (mm) { int v = [t substringWithRange:[mm rangeAtIndex:2]].intValue; if (v >= 1 && v <= 10) { gLevel = v; gHudLvOK = YES; } continue; }
        if (b.origin.x > 0.82 && b.origin.y > 0.08 && b.origin.y < 0.92) {                    // danh sách người chơi bên phải: các số 0..100
            NSString *tr = [t stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
            NSString *dg = [[tr componentsSeparatedByCharactersInSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet] componentsJoinedByString:@""];
            if (dg.length && dg.length <= 3 && [dg isEqualToString:tr] && dg.intValue <= 100) nums.push_back({dg.intValue, b});
        }
    }
    if (nums.size() >= 3) {                                     // máu của mình: không lớn hơn máu đã biết, hàng sáng/nổi bật nhất
        int bi = -1; double bs = 1e9;
        for (size_t i = 0; i < nums.size(); i++) {
            if (gHp >= 0 && nums[i].v > gHp) continue;
            CGRect rr = CGRectMake(MAX(0.0, nums[i].b.origin.x - 0.09), nums[i].b.origin.y, 0.09 + nums[i].b.size.width, nums[i].b.size.height);
            cv::Rect px((int)(rr.origin.x * m.cols), (int)(rr.origin.y * m.rows), (int)(rr.size.width * m.cols), (int)(rr.size.height * m.rows));
            px &= cv::Rect(0, 0, m.cols, m.rows); double br = 0; if (px.area() > 0) { cv::Mat g; cv::cvtColor(m(px), g, cv::COLOR_BGR2GRAY); br = cv::mean(g)[0]; }
            double sc = (gHp >= 0 ? (gHp - nums[i].v) : 0) - br / 255.0 * 3.0;
            if (sc < bs) { bs = sc; bi = (int)i; }
        }
        if (bi >= 0) { gHp = nums[bi].v; gHpROI = padRect(nums[bi].b, 0.01, 0.006); gHudHpOK = YES; }
    }
}
static void AISense(void) {                                    // đọc HUD mỗi ~1.5 giây (OCR khá tốn nên không đọc mỗi vòng quét)
    if (now_() < gAINextSense) return; gAINextSense = now_() + 1.5;
    if (now_() >= gAINextFull) { gAINextFull = now_() + 3.0; AIAutoHud(); }     // đọc toàn khung hình mỗi 3 giây
    int gold = readGold();
    if (gold >= 0 && gold < 999) gGold = gold;
    gAIp = AIWinEstimate(); gAIFloor = AIFloorCalc();
    gAIInfo = gStageMaj ? [NSString stringWithFormat:@"Vòng %d-%d · Cấp %@ · Máu %@ · Vàng %@ · Thắng ước lượng %@ · Giữ ≥ %d vàng", gStageMaj, gStageMin, gLevel > 0 ? @(gLevel).stringValue : @"?", gHp >= 0 ? @(gHp).stringValue : @"?", gGold >= 0 ? @(gGold).stringValue : @"?", gAIp >= 0 ? [NSString stringWithFormat:@"~%.0f%%", gAIp * 100] : @"?", gAIFloor]
                        : [NSString stringWithFormat:@"AI đang tự tìm vòng đấu, cấp và máu trên màn hình... (đang dùng mốc vàng thủ công) %@", gGrabWhy.length ? [@"Lỗi đọc màn hình: " stringByAppendingString:gGrabWhy] : @""];
    if (gAIComp.length) gAIInfo = [gAIInfo stringByAppendingFormat:@" · Đội hình: %@", gAIComp];
    if (gMetaInfo.length) gAIInfo = [gAIInfo stringByAppendingFormat:@"\n%@", gMetaInfo];
}


// ---------- Tối ưu game (tích hợp từ GameBoost, bản mạnh) ----------
// Không phụ thuộc engine: tự tìm khung vẽ của game theo CAMetalLayer (Unity, Unreal... đều được), thử từng cách đổi độ phân giải và tự hoàn tác nếu hình đen hoặc đứng.
static void UpdateCap(void);
static char kGbOurs, kGbReq, kGbReqR;
typedef struct { float minimum, maximum, preferred; } GbRange;                        // cùng bố cục CAFrameRateRange
static NSHashTable<CADisplayLink *> *gbLinks; static IMP gbOrigSetFps, gbOrigMake, gbOrigRange;
static UIView *gbRV; static CAMetalLayer *gbML; static NSString *gbRVName = @"", *gbScaleMsg = @"";
static int gbMode = 0;                                                                // 0 chưa thử, 1 contentScaleFactor, 2 drawableSize, -1 game không cho đổi an toàn
static CGFloat gbBaseCSF = 0; static CGSize gbBaseDrawable; static BOOL gbCsfActive = NO;
static double gbDrsScale = 1.0; static CGFloat gbBrightSaved = -1;
static int gbHist[120], gbHistN = 0, gbHistI = 0;
static std::map<Class, IMP> gbCsfOrig;
static int gbThermal(void) {
    switch (NSProcessInfo.processInfo.thermalState) { case NSProcessInfoThermalStateFair: return 1; case NSProcessInfoThermalStateSerious: return 2; case NSProcessInfoThermalStateCritical: return 3; default: return 0; }
}
static int gbEffFps(void) {
    int f = gbFps;
    int t = gbThermal();
    if (gbAuto) {
        if (t >= 3) f = MIN(f > 0 ? f : 60, 30);
        else if (t == 2) f = MIN(f > 0 ? f : 60, 60);
        else if (f == 0) f = MIN(120, (int)UIScreen.mainScreen.maximumFramesPerSecond);
    }
    if (!gbAdaptive) return f;
    if (t >= 2) return 30;
    if (t == 1 && (f == 0 || f > 60)) return 60;
    return f;
}
static double gbEffScale(void) {
    double v = gbDRS ? MIN(gbScale, gbDrsScale) : gbScale;
    if (gbAdaptive) { int t = gbThermal(); if (t >= 3) v = MIN(v, 0.70); else if (t == 2) v = MIN(v, 0.85); }
    return v;
}
static NSInteger gbClamp(NSInteger v) { NSInteger mx = UIScreen.mainScreen.maximumFramesPerSecond; return v > mx ? mx : v; }
// --- FPS: cả preferredFramesPerSecond lẫn preferredFrameRateRange (iOS 15+) ---
static void gb_setFps(CADisplayLink *self, SEL _cmd, NSInteger v) {
    if (!objc_getAssociatedObject(self, &kGbOurs)) {
        @synchronized (gbLinks) { [gbLinks addObject:self]; }
        objc_setAssociatedObject(self, &kGbReq, @(v), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        int e = gbEffFps(); if (e > 0) v = gbClamp(e);
    }
    ((void (*)(id, SEL, NSInteger))gbOrigSetFps)(self, _cmd, v);
}
static void gb_setRange(CADisplayLink *self, SEL _cmd, GbRange r) {
    @synchronized (gbLinks) { [gbLinks addObject:self]; }
    objc_setAssociatedObject(self, &kGbReqR, [NSValue valueWithBytes:&r objCType:@encode(GbRange)], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    int e = gbEffFps(); if (e > 0) r.minimum = r.maximum = r.preferred = (float)gbClamp(e);
    ((void (*)(id, SEL, GbRange))gbOrigRange)(self, _cmd, r);
}
static id gb_makeLink(id self, SEL _cmd, id target, SEL sel) {
    CADisplayLink *l = ((id (*)(id, SEL, id, SEL))gbOrigMake)(self, _cmd, target, sel);
    if (l) { @synchronized (gbLinks) { [gbLinks addObject:l]; } int e = gbEffFps(); if (e > 0 && gbOrigSetFps) ((void (*)(id, SEL, NSInteger))gbOrigSetFps)(l, @selector(setPreferredFramesPerSecond:), gbClamp(e)); }
    return l;
}
static void gbApplyFps(void) {
    NSArray *all; @synchronized (gbLinks) { all = gbLinks.allObjects; } int e = gbEffFps();
    for (CADisplayLink *l in all) {
        if (gbOrigSetFps) { NSInteger req = [objc_getAssociatedObject(l, &kGbReq) integerValue]; ((void (*)(id, SEL, NSInteger))gbOrigSetFps)(l, @selector(setPreferredFramesPerSecond:), e > 0 ? gbClamp(e) : req); }
        if (gbOrigRange) {
            GbRange r = {0, 0, 0}; NSValue *rv = objc_getAssociatedObject(l, &kGbReqR);
            if (e > 0) r.minimum = r.maximum = r.preferred = (float)gbClamp(e); else if (rv) [rv getValue:&r]; else continue;
            ((void (*)(id, SEL, GbRange))gbOrigRange)(l, @selector(setPreferredFrameRateRange:), r);
        }
    }
}
// --- Độ phân giải: tìm khung vẽ theo CAMetalLayer, thử contentScaleFactor rồi drawableSize, kiểm tra sức khoẻ khung hình ---
static void gb_setCSF(UIView *self, SEL _cmd, CGFloat v) {
    IMP o = nil; for (Class c = object_getClass(self); c && !o; c = class_getSuperclass(c)) { auto it = gbCsfOrig.find(c); if (it != gbCsfOrig.end()) o = it->second; }
    if (!o) return;
    if (self == gbRV && gbCsfActive) v = MAX(1.0, gbBaseCSF * gbEffScale());
    ((void (*)(id, SEL, CGFloat))o)(self, _cmd, v);
}
static void gbInstallCSF(Class c) {
    if (gbCsfOrig.count(c)) return; SEL sel = @selector(setContentScaleFactor:); Method m = class_getInstanceMethod(c, sel); if (!m) return;
    IMP orig = method_getImplementation(m);
    if (class_addMethod(c, sel, (IMP)gb_setCSF, method_getTypeEncoding(m))) gbCsfOrig[c] = orig;     // lớp con chưa có bản riêng: chỉ thêm cho lớp đó, không đụng UIView
    else gbCsfOrig[c] = method_setImplementation(class_getInstanceMethod(c, sel), (IMP)gb_setCSF);
}
static void gbWalk(UIView *v, UIView **best, CGFloat *ba) {
    if ([v.layer isKindOfClass:CAMetalLayer.class]) { CGFloat a = v.bounds.size.width * v.bounds.size.height; if (a > *ba) { *ba = a; *best = v; } }
    for (UIView *x in v.subviews) gbWalk(x, best, ba);
}
static void gbFindRV(void) {
    UIView *best = nil; CGFloat ba = 0; for (UIWindow *w in UIApplication.sharedApplication.windows) gbWalk(w, &best, &ba);
    if (!best) return;
    if (best != gbRV) {
        BOOL wasActive = gbCsfActive;
        gbCsfActive = NO;
        gbRV = best; gbML = (CAMetalLayer *)best.layer; gbRVName = NSStringFromClass(object_getClass(best));
        gbBaseCSF = best.contentScaleFactor; gbBaseDrawable = gbML.drawableSize; gbInstallCSF(object_getClass(best));
        gbCsfActive = wasActive;
    }
}
static void gbSet(int mode, double sc) {
    if (mode == 1) { gbCsfActive = YES; [gbRV setContentScaleFactor:gbBaseCSF]; }              // đi qua hook nên tự nhân hệ số
    else { gbCsfActive = NO; gbML.drawableSize = CGSizeMake(round(gbBaseDrawable.width * sc / 2) * 2, round(gbBaseDrawable.height * sc / 2) * 2); }
}
static void gbRevert(int mode) { if (mode == 1) { gbCsfActive = NO; [gbRV setContentScaleFactor:gbBaseCSF]; } else gbML.drawableSize = gbBaseDrawable; }
static BOOL gbHealthy(uint64_t f0) {                                                          // khung hình vẫn chạy và không bị đen/đứng
    if (gbFrames.load() - f0 < 5) return NO;
    cv::Mat m; if (grab(CGRectMake(0.3, 0.3, 0.4, 0.4), m)) { cv::Scalar mn, sd; cv::meanStdDev(m, mn, sd); if (mn[0] + mn[1] + mn[2] < 6 && sd[0] + sd[1] + sd[2] < 3) return NO; }
    return YES;
}
static void gbTryMode(int i, double want) {
    if (i >= 2) { gbMode = -1; gbProbing = NO; gbScaleMsg = @"game không cho đổi độ phân giải an toàn (đã tự hoàn tác)"; return; }
    int m = i + 1; gbProbing = YES; UpdateCap(); uint64_t f0 = gbFrames.load(); gbSet(m, want);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (gbHealthy(f0)) { gbMode = m; gbProbing = NO; gbScaleMsg = [NSString stringWithFormat:@"đổi độ phân giải hoạt động (cách %d)", m]; }
        else { gbRevert(m); dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.7 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ gbTryMode(i + 1, want); }); }
    });
}
static void gbApplyScale(void) {
    if (gbProbing || gbMode == -1) return;
    double want = gbEffScale(); if (want >= 0.999 && gbMode == 0) return;
    gbFindRV(); if (!gbRV || !gbML) { gbScaleMsg = @"chưa thấy khung vẽ của game"; return; }
    if (gbMode > 0) { gbSet(gbMode, want); return; }
    gbTryMode(0, want);
}
static void gbApplyBuf(void) { gbFindRV(); if (gbML) gbML.maximumDrawableCount = gbBuf2 ? 2 : 3; }     // 2 bộ đệm: ít RAM và độ trễ hơn
static void gbApplyAll(void) { gbApplyFps(); gbApplyScale(); gbApplyBuf(); }
static int gbScaleGen = 0;
static void gbScaleSoon(void) { int g = ++gbScaleGen; dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ if (g == gbScaleGen) gbApplyScale(); }); }
// --- Bộ nhớ ---
static uint64_t gbFootprint(void) { task_vm_info_data_t i; mach_msg_type_number_t c = TASK_VM_INFO_COUNT; return task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&i, &c) == KERN_SUCCESS ? i.phys_footprint : 0; }
static uint64_t gbCleanMem(void) { uint64_t a = gbFootprint(); [NSURLCache.sharedURLCache removeAllCachedResponses]; malloc_zone_pressure_relief(NULL, 0); uint64_t b = gbFootprint(); return a > b ? a - b : 0; }
static uint64_t gbDeepClean(void) {                              // thử nghiệm: báo cho game biết thiếu bộ nhớ để nó tự xả cache (có thể giật nhẹ khi tải lại)
    uint64_t a = gbFootprint(); gbCleanMem(); id<UIApplicationDelegate> d = UIApplication.sharedApplication.delegate;
    if ([d respondsToSelector:@selector(applicationDidReceiveMemoryWarning:)]) [d applicationDidReceiveMemoryWarning:UIApplication.sharedApplication];
    uint64_t b = gbFootprint(); return a > b ? a - b : 0;
}
// --- Chế độ nhanh ---
static void gbPreset(int k) {
    switch (k) {
        case 0: gbFps = 0;  gbScale = 1.0;  gbDRS = YES; gbDim = NO; gbAdaptive = YES; gbAuto = YES; gbAwake = YES; break;
        case 1: gbFps = 60; gbScale = 0.90; gbDRS = YES; gbDim = NO; gbAdaptive = YES; gbAuto = YES; gbAwake = YES; break;
        case 2: gbFps = 30; gbScale = 0.75; gbDRS = YES; gbDim = YES; gbAdaptive = YES; gbAuto = YES; gbBuf2 = YES; gbClean = YES; gbAwake = YES; break;
        default: gbFps = 30; gbScale = 0.70; gbDRS = YES; gbDim = YES; gbAdaptive = YES; gbAuto = YES; gbBuf2 = YES; gbClean = YES; gbAwake = YES; break;
    }
    gbDrsScale = 1.0; gbApplyAll(); SaveSoon();
}
// --- Vòng 0.5 giây ---
static void gbTickCore(void) {
    static double lastT = 0, lastChange = 0, lastAutoChange = 0, lastFind = 0; static uint64_t lastN = 0; static int cnt = 0, lowFpsTicks = 0;
    double t = now_(); uint64_t n = gbFrames.load();
    if (t - lastFind > 5.0) { lastFind = t; gbFindRV(); }
    if (lastT == 0) { lastT = t; lastN = n; }
    else if (t - lastT >= 0.4) { gbFpsNow = (int)lround((double)(n - lastN) / (t - lastT)); lastT = t; lastN = n; gbHist[gbHistI] = gbFpsNow; gbHistI = (gbHistI + 1) % 120; if (gbHistN < 120) gbHistN++; }
    if (gbAwake) UIApplication.sharedApplication.idleTimerDisabled = YES;
    if (gbClean && ++cnt >= 90) { cnt = 0; gbCleanMem(); }
    BOOL wantDim = gbDim && (gBuyOn || gRollOn);                    // bot đang chạy: hạ độ sáng màn hình để bớt nóng và hao pin
    if (wantDim && gbBrightSaved < 0) { gbBrightSaved = UIScreen.mainScreen.brightness; UIScreen.mainScreen.brightness = MIN(gbBrightSaved, 0.25); }
    else if (!wantDim && gbBrightSaved >= 0) { UIScreen.mainScreen.brightness = gbBrightSaved; gbBrightSaved = -1; }
    // Tự tối ưu đa lớp: thay đổi FPS/bộ đệm/độ phân giải theo tải thực tế và nhiệt độ
    if (gbAuto && gbHistN >= 8 && t - lastAutoChange > 3.0) {
        int target = gbEffFps();
        if (target <= 0) target = MIN(120, (int)UIScreen.mainScreen.maximumFramesPerSecond);
        double cur = 0; for (int k = 0; k < 8; k++) cur += gbHist[(gbHistI - 1 - k + 240) % 120]; cur /= 8;
        int thermal = gbThermal();
        if (cur < target * 0.82 || thermal >= 2) {
            lowFpsTicks++;
            if (gbDrsScale > 0.55) {
                gbDrsScale = MAX(0.55, gbDrsScale - (thermal >= 3 ? 0.10 : 0.05));
                gbBuf2 = YES; gbApplyBuf(); gbApplyScale(); lowFpsTicks = 0; lastAutoChange = t;
            }
            if (lowFpsTicks >= 4) { gbCleanMem(); gbBuf2 = YES; gbApplyBuf(); lowFpsTicks = 0; }
        } else if (cur >= target * 0.96 && thermal == 0) {
            lowFpsTicks = 0;
            if (gbDrsScale < gbScale && t - lastAutoChange > 10) {
                gbDrsScale = MIN(gbScale, gbDrsScale + 0.05);
                gbApplyScale(); lastAutoChange = t;
            }
        } else lowFpsTicks = 0;
    }
    // DRS: tự cân độ phân giải theo FPS đo được
    if (!gbDRS) { gbDrsScale = 1.0; }
    else if (!gbAuto && gbMode > 0 && gbHistN >= 24 && !gbProbing) {
        std::vector<int> v(gbHist, gbHist + gbHistN); std::sort(v.begin(), v.end()); double target = v[(size_t)(v.size() * 0.9)]; if (gbFps > 0) target = MIN(target, (double)gbFps);
        double cur = 0; for (int k = 0; k < 6; k++) cur += gbHist[(gbHistI - 1 - k + 240) % 120]; cur /= 6;
        if (cur >= 15 && t - lastChange > 4) {
            if (cur < target * 0.88 && gbDrsScale > 0.6) { gbDrsScale = MAX(0.6, gbDrsScale - 0.05); lastChange = t; gbApplyScale(); }
            else if (cur >= target * 0.97 && gbDrsScale < gbScale && t - lastChange > 12) { gbDrsScale = MIN(gbScale, gbDrsScale + 0.05); lastChange = t; gbApplyScale(); }
        }
    }
}
static NSString *gbStatusText(void) {
    NSArray *th = @[@"bình thường", @"hơi nóng", @"nóng", @"rất nóng"];
    return [NSString stringWithFormat:@"FPS %d · RAM %.0f MB · Máy %@\nÁp dụng: %@ FPS, độ phân giải %.0f%%\nKhung vẽ: %@ · %@", gbFpsNow, gbFootprint() / 1048576.0, th[gbThermal()],
            gbEffFps() > 0 ? @(gbEffFps()).stringValue : @"theo game", gbEffScale() * 100, gbRVName.length ? gbRVName : @"chưa thấy", gbScaleMsg.length ? gbScaleMsg : @"chưa thử đổi độ phân giải"];
}
static void gbInstall(void) {
    gbLinks = [NSHashTable weakObjectsHashTable];
    Method m = class_getInstanceMethod(CADisplayLink.class, @selector(setPreferredFramesPerSecond:)); if (m) gbOrigSetFps = method_setImplementation(m, (IMP)gb_setFps);
    Method mr = class_getInstanceMethod(CADisplayLink.class, @selector(setPreferredFrameRateRange:)); if (mr) gbOrigRange = method_setImplementation(mr, (IMP)gb_setRange);
    Method mk = class_getClassMethod(CADisplayLink.class, @selector(displayLinkWithTarget:selector:)); if (mk && gbOrigSetFps) gbOrigMake = method_setImplementation(mk, (IMP)gb_makeLink);
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    [nc addObserverForName:NSProcessInfoThermalStateDidChangeNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) { gbApplyAll(); }];
    [nc addObserverForName:UIApplicationDidReceiveMemoryWarningNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) { gbCleanMem(); }];
    [nc addObserverForName:UIApplicationWillResignActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) { if (gbBrightSaved >= 0) { UIScreen.mainScreen.brightness = gbBrightSaved; gbBrightSaved = -1; } }];   // thoát game thì trả lại độ sáng
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ gbApplyAll(); });   // engine tạo khung vẽ muộn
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
            gBusyUntil[i] = now_() + 0.4; bought++; gBuys++; if (bn) gOwned[bn.UTF8String]++;
            if (gAIAuto) AIPickComp();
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
        if (gCoachNow) { gCoachNow = NO; @autoreleasepool { AICoachScan(NO); } continue; }
        if (gSellNow || gProbeBench) { BOOL pr = gProbeBench; gSellNow = NO; gProbeBench = NO; @autoreleasepool { AISellSweep(pr); } continue; }   // chạy ở luồng nền vì tap giả dùng dispatch_sync lên main
        if (gCollect) { @autoreleasepool { collectScan(); } }
        BOOL active = gBuyOn || gRollOn || gAI || gAISell || gAIAuto || gCoach;
        if (!active || (!gChamps.count && !gCollect && !gAI && !gAISell && !gAIAuto && !gCoach)) { usleep(gCollect ? 250000 : 100000); continue; }
        BOOL acted = NO;
        @autoreleasepool {
            if (gAI) AISense();
            if (gCoach && gStageMaj >= 2 && now_() >= gCoachNext) {
                gCoachNext = now_() + 20.0;
                AICoachScan(YES);
                acted = YES;
            }
            if (gSellDue && gAISell) { gSellDue = NO; AISellSweep(NO); acted = YES; }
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

static void saveConfig(void) {
    if (!gCfg) return;
    gCfg[@"champions"] = gChamps ?: @[];
    gCfg[@"threshold"] = @(gThreshold); gCfg[@"sleep"] = @(gSleep); gCfg[@"rerollCooldown"] = @(gRerollCD);
    gCfg[@"economy"] = @(gEconomy); gCfg[@"minGold"] = @(gMinGold); gCfg[@"season"] = gSeason; gCfg[@"rerollDetect"] = @(gRerollDetect); gCfg[@"matchName"] = @(gMatchName); gCfg[@"ai"] = @(gAI); gCfg[@"aiRisk"] = @(gAIRisk); gCfg[@"aiSell"] = @(gAISell); gCfg[@"aiSellDry"] = @(gAIDry); gCfg[@"aiAuto"] = @(gAIAuto); gCfg[@"aiCoach"] = @(gCoach); gCfg[@"gbFps"] = @(gbFps); gCfg[@"gbScale"] = @(gbScale); gCfg[@"gbAdaptive"] = @(gbAdaptive); gCfg[@"gbAwake"] = @(gbAwake); gCfg[@"gbClean"] = @(gbClean); gCfg[@"gbShowFps"] = @(gbShowFps); gCfg[@"gbDRS"] = @(gbDRS); gCfg[@"gbBuf2"] = @(gbBuf2); gCfg[@"gbDim"] = @(gbDim); gCfg[@"gbAuto"] = @(gbAuto);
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
// ---------- Đồng bộ meta từ MetaTFT ----------
static NSDictionary<NSString *, NSNumber *> *CostMap(NSString *season);
static NSString *MetaNorm(NSString *s) { return [[[s lowercaseString] componentsSeparatedByCharactersInSet:NSCharacterSet.alphanumericCharacterSet.invertedSet] componentsJoinedByString:@""]; }
static id MetaFind(NSDictionary *d, NSArray<NSString *> *keys) {
    for (NSDictionary *src in @[d, d[@"overall"] ?: @{}, d[@"stats"] ?: @{}]) { if (![src isKindOfClass:NSDictionary.class]) continue; for (NSString *k in keys) if (src[k] && src[k] != NSNull.null) return src[k]; }
    return nil;
}
static NSArray<NSString *> *MetaUnits(id u, NSDictionary<NSString *, NSString *> *norm) {
    NSMutableArray *raw = [NSMutableArray array];
    if ([u isKindOfClass:NSString.class]) { for (NSString *p in [u componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@",;| \n"]]) if (p.length) [raw addObject:p]; }
    else if ([u isKindOfClass:NSArray.class]) for (id e in u) {
        if ([e isKindOfClass:NSString.class]) [raw addObject:e];
        else if ([e isKindOfClass:NSDictionary.class]) for (NSString *k in @[@"name", @"id", @"unit", @"character_id", @"apiName", @"unitId"]) if ([e[k] isKindOfClass:NSString.class]) { [raw addObject:e[k]]; break; }
    }
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *r0 in raw) {
        NSString *r = r0; NSRange us = [r rangeOfString:@"_"]; if ([r.uppercaseString hasPrefix:@"TFT"] && us.location != NSNotFound) r = [r substringFromIndex:us.location + 1];   // TFT16_Ahri -> Ahri
        NSString *nm = norm[MetaNorm(r)]; if (nm && ![out containsObject:nm]) [out addObject:nm];
    }
    return out;
}
static void MetaCollect(id node, NSDictionary<NSString *, NSString *> *norm, NSMutableArray *out, int depth) {
    if (depth > 9) return;
    if ([node isKindOfClass:NSDictionary.class]) {
        NSDictionary *d = node; id u = d[@"units"] ?: d[@"champions"] ?: d[@"units_string"] ?: d[@"unit_string"];
        NSArray *units = u ? MetaUnits(u, norm) : nil;
        if (units.count >= 3) {
            NSMutableDictionary *c = [NSMutableDictionary dictionary]; c[@"champions"] = units;
            id nm = MetaFind(d, @[@"name_string", @"name", @"comp_name", @"title", @"label"]);
            if ([nm isKindOfClass:NSArray.class]) nm = [(NSArray *)nm componentsJoinedByString:@" "];
            c[@"name"] = [nm isKindOfClass:NSString.class] && [(NSString *)nm length] ? nm : [NSString stringWithFormat:@"%@ · %@", units[0], units[1]];
            id av = MetaFind(d, @[@"avg_placement", @"avgPlacement", @"avg", @"avg_place", @"avgPlace", @"placement"]); if ([av respondsToSelector:@selector(doubleValue)] && [av doubleValue] > 0) c[@"avgPlace"] = @([av doubleValue]);
            id wr = MetaFind(d, @[@"win_rate", @"winRate", @"top1", @"first_place_rate"]); if ([wr respondsToSelector:@selector(doubleValue)]) { double w = [wr doubleValue]; if (w > 1) w /= 100; if (w > 0) c[@"winRate"] = @(w); }
            id pr = MetaFind(d, @[@"pick_rate", @"pickRate", @"play_rate"]); if ([pr respondsToSelector:@selector(doubleValue)]) c[@"pickRate"] = @([pr doubleValue]);
            [out addObject:c]; return;
        }
        for (id v in d.allValues) MetaCollect(v, norm, out, depth + 1);
    } else if ([node isKindOfClass:NSArray.class]) for (id v in node) MetaCollect(v, norm, out, depth + 1);
}
// Tải meta từ MetaTFT (mặc định: api-hc.metatft.com comps_data, đổi được bằng "metaURL" trong config.json), ghi thành comps.json kèm hạng trung bình và tỉ lệ thắng
static void fetchMeta(void (^done)(NSString *msg)) {
    NSString *u = gCfg[@"metaURL"]; if (![u isKindOfClass:NSString.class] || !u.length) u = @"https://api-hc.metatft.com/tft-comps-api/comps_data?queue=1100";
    NSURL *url = [NSURL URLWithString:u]; if (!url) { done(@"metaURL không hợp lệ"); return; }
    NSMutableURLRequest *rq = [NSMutableURLRequest requestWithURL:url cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:25];
    [rq setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    [[NSURLSession.sharedSession dataTaskWithRequest:rq completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        NSMutableArray *out = [NSMutableArray array]; id j = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
        if (j) {
            NSMutableDictionary *norm = [NSMutableDictionary dictionary]; for (NSString *n in CostMap(gSeason).allKeys) norm[MetaNorm(n)] = n;
            MetaCollect(j, norm, out, 0);
        }
        NSMutableSet *seen = [NSMutableSet set]; NSMutableArray *uniq = [NSMutableArray array];
        for (NSDictionary *c in out) { NSString *k = [[(NSArray *)c[@"champions"] sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@","]; if (![seen containsObject:k]) { [seen addObject:k]; [uniq addObject:c]; } }
        [uniq sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) { return [(a[@"avgPlace"] ?: @9) compare:(b[@"avgPlace"] ?: @9)]; }];
        if (uniq.count > 40) [uniq removeObjectsInRange:NSMakeRange(40, uniq.count - 40)];
        if (d) [d writeToFile:[dir() stringByAppendingPathComponent:@"meta_raw.json"] atomically:YES];      // bản gốc để kiểm tra khi đọc sai
        dispatch_async(dispatch_get_main_queue(), ^{
            if (e || !d) { done([@"Không tải được MetaTFT: " stringByAppendingString:e.localizedDescription ?: @"không có dữ liệu"]); return; }
            if (!uniq.count) { done(@"Tải được nhưng không đọc ra đội hình nào (xem meta_raw.json trong Documents/AutoTFT, gửi file đó để chỉnh bộ đọc)"); return; }
            [[NSJSONSerialization dataWithJSONObject:uniq options:NSJSONWritingPrettyPrinted error:nil] writeToFile:[dir() stringByAppendingPathComponent:@"comps.json"] atomically:YES];
            loadComps(); gMetaLast = NSDate.date.timeIntervalSince1970;
            NSDateFormatter *f = [NSDateFormatter new]; f.dateFormat = @"HH:mm dd/MM";
            gMetaInfo = [NSString stringWithFormat:@"MetaTFT: %lu đội hình · cập nhật %@", (unsigned long)uniq.count, [f stringFromDate:NSDate.date]];
            gScanGen++; done([NSString stringWithFormat:@"Đã đồng bộ MetaTFT: %lu đội hình", (unsigned long)uniq.count]);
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
static BOOL gExpanded = NO, gPick = NO, gWebLoaded = NO, gSaveMode = NO, gMinimized = NO;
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
static void LiquidPress(UIButton *b) {
    __weak UIButton *wb = b;
    [b addAction:[UIAction actionWithHandler:^(UIAction *a) {
        [UIView animateWithDuration:0.10 delay:0 options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionCurveEaseOut animations:^{
            wb.transform = CGAffineTransformMakeScale(0.94, 0.94); wb.alpha = 0.82;
        } completion:nil];
    }] forControlEvents:UIControlEventTouchDown];
    UIControlEvents evs[] = { UIControlEventTouchUpInside, UIControlEventTouchUpOutside, UIControlEventTouchCancel, UIControlEventTouchDragExit };
    for (NSUInteger i = 0; i < 4; i++) {
        UIControlEvents ev = evs[i];
        [b addAction:[UIAction actionWithHandler:^(UIAction *a) {
            [UIView animateWithDuration:0.18 delay:0 options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionCurveEaseOut animations:^{
                wb.transform = CGAffineTransformIdentity; wb.alpha = 1.0;
            } completion:nil];
        }] forControlEvents:ev];
    }
}
static UIButton *Pill(NSString *t, UIColor *c, void (^act)(void)) {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    [b setTitle:t forState:UIControlStateNormal]; [b setTitleColor:c forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:11 weight:UIFontWeightSemibold];
    b.backgroundColor = [c colorWithAlphaComponent:0.10];
    b.layer.cornerRadius = 8; b.layer.borderWidth = 0.8; b.layer.borderColor = [c colorWithAlphaComponent:0.55].CGColor;
    b.contentEdgeInsets = UIEdgeInsetsMake(5, 11, 5, 11);
    [b setContentHuggingPriority:1000 forAxis:UILayoutConstraintAxisHorizontal];
    [b addAction:[UIAction actionWithHandler:^(UIAction *a) { act(); }] forControlEvents:UIControlEventTouchUpInside];
    LiquidPress(b);
    return b;
}
static UIStackView *VStack(CGFloat sp) { UIStackView *s = [UIStackView new]; s.axis = UILayoutConstraintAxisVertical; s.spacing = sp; return s; }
static UIStackView *HStack(CGFloat sp) { UIStackView *s = [UIStackView new]; s.axis = UILayoutConstraintAxisHorizontal; s.spacing = sp; s.alignment = UIStackViewAlignmentCenter; return s; }
static UIView *Card(UIView *inner) {
    UIView *c = [UIView new]; c.backgroundColor = [HEX(0x20293a) colorWithAlphaComponent:0.72]; c.layer.cornerRadius = 14;
    c.layer.borderWidth = 0.8; c.layer.borderColor = [UIColor.whiteColor colorWithAlphaComponent:0.12].CGColor;
    c.layer.shadowColor = UIColor.blackColor.CGColor; c.layer.shadowOpacity = 0.24; c.layer.shadowRadius = 8; c.layer.shadowOffset = CGSizeMake(0, 3);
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
    LiquidPress(b);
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
    if (gTabs) for (NSInteger i = 0; i < gTabs.count; i++) gTabs[i].frame = CGRectMake(6, 40 + i * 34, 76, 30);
    gChipGold.frame = CGRectMake(W - 222, 6, 62, 22); gChipRoll.frame = CGRectMake(W - 156, 6, 54, 22); gChipBuy.frame = CGRectMake(W - 98, 6, 58, 22);
    gMinBtn.frame = CGRectMake(W - 36, 6, 28, 22);
    if (gFold) {
        gFold.hidden = NO;
        gFold.frame = CGRectMake(6, H - 34, 76, 28);
        gFold.userInteractionEnabled = YES;
        [gFold setTitle:gMinimized ? @"Mở rộng" : @"Thu gọn" forState:UIControlStateNormal];
        [gPanel bringSubviewToFront:gFold];
    }
    gContent.frame = CGRectMake(88, 38, W - 94, H - 44);
    gToast.frame = CGRectMake(8, gContent.bounds.size.height - 26, gContent.bounds.size.width - 16, 22);
    if (gPages) for (UIView *p in gPages) { p.frame = gContent.bounds; p.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight; [p setNeedsLayout]; }
    if (gTeamPage) {
        gTeamPage.frame = gContent.bounds;
        if (gWeb) gWeb.frame = CGRectMake(0, 32, gContent.bounds.size.width, MAX(gContent.bounds.size.height - 32, 100));
        if (gTeamList) gTeamList.frame = CGRectMake(0, 32, gContent.bounds.size.width, MAX(gContent.bounds.size.height - 32, 100));
        if (gTraitList) gTraitList.frame = gTeamList.frame;
    }
    if (gLicView) gLicView.frame = CGRectMake(0, 34, W, H - 34);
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
    LiquidPress(b);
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
        UIStackView *coach = VStack(6);
        [coach addArrangedSubview:L(@"AI Coach", 13, HEX(0xf2f2f2), UIFontWeightMedium)];
        gCoachLabel = L(gCoach ? (gCoachInfo.length ? gCoachInfo : @"AI Coach đang chờ dữ liệu đối thủ.") : @"AI Coach đang tắt", 10, HEX(0x8b94a7), UIFontWeightRegular); gCoachLabel.numberOfLines = 5; [coach addArrangedSubview:gCoachLabel];
        UIStackView *coachButtons = HStack(6);
        [coachButtons addArrangedSubview:Pill(@"🎯 Meta + Shop + Đối thủ", HEX(0xe8b84a), ^{ gCoachNow = YES; Toast(@"Coach đang quét shop, board và đối thủ..."); })];
        [coachButtons addArrangedSubview:[UIView new]]; [coach addArrangedSubview:coachButtons];
        UIStackView *ab = HStack(6);
        [ab addArrangedSubview:L(@"Tự quét toàn màn hình · không cần toạ độ HUD", 10, HEX(0x8b94a7), UIFontWeightRegular)];
        [ab addArrangedSubview:[UIView new]]; [ac addArrangedSubview:ab];
        UIStackView *ab2 = HStack(6);
        [ab2 addArrangedSubview:Pill(@"📦 Dò kho", HEX(0x4ad6b0), ^{ gProbeBench = YES; Toast(@"Đang dò kho..."); })];
        [ab2 addArrangedSubview:Pill(@"🗑 Quét & bán", HEX(0xe24b4a), ^{ gSellNow = YES; Toast(gAIDry ? @"Đang quét (chế độ thử)..." : @"Đang quét và bán..."); })];
        [ab2 addArrangedSubview:[UIView new]]; [ac addArrangedSubview:ab2];
        UIStackView *ab3 = HStack(6);
        [ab3 addArrangedSubview:Pill(@"📈 Đồng bộ MetaTFT", HEX(0xe8b84a), ^{ Toast(@"Đang tải MetaTFT..."); fetchMeta(^(NSString *m) { Toast(m); ReloadPage(1); }); })];
        [ab3 addArrangedSubview:[UIView new]]; [ac addArrangedSubview:ab3];
        return PageWith(@[
            RowSwitch(@"AI xoay thông minh", @"Tự chọn mốc vàng giữ lại theo vòng, máu và ước lượng tỉ lệ thắng", gAI, ^(BOOL on) { gAI = on; gAINextSense = 0; saveConfig(); }),
            RowSlider(@"Phong cách AI (-1 an toàn, +1 liều)", -1, 1, gAIRisk, @"%.1f", ^(float v) { gAIRisk = v; SaveSoon(); }),
            Card(ac),
            Card(coach),
            RowSwitch(@"AI Coach phân tích đối thủ", @"Tự spectate và quét bảng đối thủ, so tranh tướng và đưa gợi ý pivot, econ, roll", gCoach, ^(BOOL on) { gCoach = on; gCoachNext = 0; if (on) gCoachInfo = @"AI Coach đang chờ dữ liệu đối thủ."; saveConfig(); }),
            RowSwitch(@"AI tự chọn đội hình", @"Chọn đội hình hợp nhất trong tab Mẫu theo tướng đã mua, rồi tự đưa tướng cần vào danh sách mua", gAIAuto, ^(BOOL on) { gAIAuto = on; saveConfig(); }),
            RowSwitch(@"AI tự bán tướng không cần", @"Mỗi vòng mới chạm từng ô kho, đọc tên và bán tướng không nằm trong danh sách mua", gAISell, ^(BOOL on) { gAISell = on; saveConfig(); }),
            RowSwitch(@"Chế độ thử (chưa bán thật)", @"Chỉ báo tướng sẽ bán, chưa bán. Tắt sau khi Dò kho đọc đúng tên.", gAIDry, ^(BOOL on) { gAIDry = on; saveConfig(); }),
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
    [c insertArrangedSubview:L(@"⚙ Cài Đặt", 13, HEX(0xe8b84a), UIFontWeightSemibold) atIndex:0];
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
    UIStackView *go = VStack(6);
    [go addArrangedSubview:L(@"Tối ưu game", 13, HEX(0xf2f2f2), UIFontWeightMedium)];
    [go addArrangedSubview:L(@"Chế độ nhanh", 10, HEX(0x8b94a7), UIFontWeightRegular)];
    UIStackView *pr = HStack(6);
    NSArray *pn = @[@"Mượt", @"Cân bằng", @"Tiết kiệm", @"AFK nhẹ"];
    for (int k = 0; k < 4; k++) [pr addArrangedSubview:Chip(pn[k], 1 + (k % 4), NO, ^{ gbPreset(k); Toast([NSString stringWithFormat:@"Đã áp dụng: %@", pn[k]]); ReloadPage(3); })];
    [pr addArrangedSubview:[UIView new]]; [go addArrangedSubview:pr];
    [go addArrangedSubview:RowSwitch(@"Tự tối ưu tối đa", @"Tự hạ nhiệt, giảm trễ và độ phân giải khi FPS tụt; tự nâng lại khi trận ổn định", gbAuto, ^(BOOL on) { gbAuto = on; gbDrsScale = 1.0; gbApplyAll(); SaveSoon(); ReloadPage(3); })];
    [go addArrangedSubview:L(@"FPS mục tiêu (ép cho vòng vẽ của game)", 10, HEX(0x8b94a7), UIFontWeightRegular)];
    UIStackView *fr = HStack(6); NSInteger mxfps = UIScreen.mainScreen.maximumFramesPerSecond;
    for (NSNumber *n in @[@0, @30, @60, @90, @120]) {
        int fv = n.intValue; if (fv > mxfps) continue;
        [fr addArrangedSubview:Chip(fv ? @(fv).stringValue : @"Game", 2, gbFps == fv, ^{ gbFps = fv; gbApplyFps(); SaveSoon(); ReloadPage(3); })];
    }
    [fr addArrangedSubview:[UIView new]]; [go addArrangedSubview:fr];
    gbStatusL = L(gbStatusText(), 10, HEX(0x8b94a7), UIFontWeightRegular); gbStatusL.numberOfLines = 4; [go addArrangedSubview:gbStatusL];
    UIStackView *cb = HStack(6);
    [cb addArrangedSubview:Pill(@"🧹 Dọn bộ nhớ", HEX(0x4ad6b0), ^{ uint64_t f = gbCleanMem(); Toast([NSString stringWithFormat:@"Đã giải phóng ~%.0f MB", f / 1048576.0]); })];
    [cb addArrangedSubview:Pill(@"🧨 Dọn sâu (thử nghiệm)", HEX(0xe24b4a), ^{ uint64_t f = gbDeepClean(); Toast([NSString stringWithFormat:@"Dọn sâu ~%.0f MB, game có thể giật nhẹ khi tải lại", f / 1048576.0]); })];
    [cb addArrangedSubview:[UIView new]]; [go addArrangedSubview:cb];
    return PageWith(@[Card(go),
        RowSlider(@"Độ phân giải tối đa (%)", 50, 100, gbScale * 100, @"%.0f", ^(float v) { gbScale = round(v / 5) * 5 / 100.0; gbDrsScale = MIN(gbDrsScale, 1.0); SaveSoon(); gbScaleSoon(); }),
        RowSwitch(@"Tự cân độ phân giải theo FPS (DRS)", @"Tụt FPS thì hạ độ phân giải từng bước, ổn định thì tăng lại. Hạ thấp quá làm tool đọc chữ kém chính xác", gbDRS, ^(BOOL on) { gbDRS = on; gbDrsScale = 1.0; gbApplyScale(); SaveSoon(); }),
        RowSwitch(@"Tự giảm khi máy nóng", @"Máy nóng: hạ về 30 FPS và giảm độ phân giải để khỏi giật", gbAdaptive, ^(BOOL on) { gbAdaptive = on; gbApplyAll(); SaveSoon(); }),
        RowSwitch(@"Giảm bộ đệm khung hình (2)", @"Ít RAM và ít trễ hơn; máy yếu có thể giật hơn thì tắt", gbBuf2, ^(BOOL on) { gbBuf2 = on; gbApplyBuf(); SaveSoon(); }),
        RowSwitch(@"Hạ độ sáng khi bot chạy", @"Tự về độ sáng cũ khi tắt bot hoặc thoát game", gbDim, ^(BOOL on) { gbDim = on; SaveSoon(); }),
        RowSwitch(@"Giữ màn hình sáng", nil, gbAwake, ^(BOOL on) { gbAwake = on; if (!on) UIApplication.sharedApplication.idleTimerDisabled = NO; SaveSoon(); }),
        RowSwitch(@"Tự dọn bộ nhớ", @"45 giây một lần và khi hệ thống cảnh báo", gbClean, ^(BOOL on) { gbClean = on; SaveSoon(); }),
        RowSwitch(@"Hiện FPS trên tiêu đề", nil, gbShowFps, ^(BOOL on) { gbShowFps = on; SaveSoon(); }),
        Card(c), Card(ct)]);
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
        gTabs[k].layer.borderWidth = on ? 0.7 : 0;
        gTabs[k].layer.borderColor = on ? HEX(0xe8b84a).CGColor : UIColor.clearColor.CGColor;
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
static void UpdateCap(void) { gCapWanted = gBuyOn || gRollOn || gCollect || gCoach || gCoachNow || gbProbing || (gPanel && !gPanel.hidden); }   // chỉ bật chụp khung hình khi cần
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
    CGRect sf = UIScreen.mainScreen.bounds;
    CGRect f0 = gOverlay.frame;
    if (g.state == UIGestureRecognizerStateBegan) { sStartOrigin = f0.origin; sStartScreen = CGPointZero; }
    CGPoint tr = [g translationInView:g.view];
    CGFloat nx = sStartOrigin.x + tr.x;
    CGFloat ny = sStartOrigin.y + tr.y;
    CGFloat mx = MAX(0, sf.size.width - f0.size.width);
    CGFloat my = MAX(0, sf.size.height - f0.size.height);
    nx = MAX(0, MIN(mx, nx));
    ny = MAX(0, MIN(my, ny));
    CGRect f = gOverlay.frame;
    f.origin = CGPointMake(nx, ny);
    gOverlay.frame = f;
}
+ (void)collapse:(BOOL)c {
    CGRect f = gOverlay.frame;
    f.size = c ? CGSizeMake(40, 40) : CGSizeMake(kW, kH);
    gOverlay.frame = f;
    gMinimized = c;
    gPanel.hidden = c;
    gBubble.hidden = !c;
    gBubble.alpha = c ? 1.0 : 0.0;
    gBubble.frame = CGRectMake(0, 0, 40, 40);
    [gBubble.superview bringSubviewToFront:gBubble];
    if (!c) ApplyLayout(kW, kH);
    UpdateCap();
    if (c && gOverlay.isKeyWindow) for (UIWindow *w in UIApplication.sharedApplication.windows) if (w != gOverlay && !w.hidden) { [w makeKeyWindow]; break; }
}
+ (void)webTap:(UITapGestureRecognizer *)g { if (!gOverlay.isKeyWindow) [gOverlay makeKeyWindow]; }
+ (BOOL)gestureRecognizer:(UIGestureRecognizer *)a shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)b { return YES; }
+ (UIButton *)tab:(NSString *)t y:(CGFloat)y idx:(NSInteger)i {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom]; b.frame = CGRectMake(6, y, 76, 30);
    [b setTitle:t forState:UIControlStateNormal]; b.titleLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
    b.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft; b.contentEdgeInsets = UIEdgeInsetsMake(0, 10, 0, 0); b.layer.cornerRadius = 8;
    [b addAction:[UIAction actionWithHandler:^(UIAction *a) { ShowTab(i); }] forControlEvents:UIControlEventTouchUpInside];
    LiquidPress(b);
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
    gPanel.backgroundColor = [HEX(0x141a26) colorWithAlphaComponent:0.58]; gPanel.layer.cornerRadius = 14;
    gPanel.layer.borderWidth = 0.8; gPanel.layer.borderColor = [UIColor.whiteColor colorWithAlphaComponent:0.16].CGColor; gPanel.clipsToBounds = YES;
    UIBlurEffect *glass = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterialDark];
    UIVisualEffectView *glassView = [[UIVisualEffectView alloc] initWithEffect:glass];
    glassView.frame = gPanel.bounds; glassView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    glassView.alpha = 0.92; [gPanel addSubview:glassView];
    [vc.view addSubview:gPanel];

    gHeader = [[UIView alloc] initWithFrame:CGRectMake(0, 0, kW, 34)];
    [gHeader addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(pan:)]];
    [gPanel addSubview:gHeader];
    UILabel *title = L(@"AutoTFT", 14, HEX(0xf2f2f2), UIFontWeightSemibold); gTitleL = title; title.adjustsFontSizeToFitWidth = YES; title.minimumScaleFactor = 0.7; title.frame = CGRectMake(36, 7, 98, 20); [gHeader addSubview:title];
    UIImage *logo = TplImage(@"_logo");
    if (logo) {
        UIImageView *lv = [[UIImageView alloc] initWithImage:logo]; lv.frame = CGRectMake(10, 6, 22, 22); lv.contentMode = UIViewContentModeScaleAspectFill;
        lv.clipsToBounds = YES; lv.layer.cornerRadius = 11; lv.layer.borderWidth = 1; lv.layer.borderColor = HEX(0xe8b84a).CGColor; [gHeader addSubview:lv];
    }
    gChipGold = [self chip:CGRectMake(kW - 222, 6, 62, 22) color:HEX(0xe8b84a)];
    gChipRoll = [self chip:CGRectMake(kW - 156, 6, 54, 22) color:HEX(0xf2f2f2)];
    gChipBuy  = [self chip:CGRectMake(kW - 98, 6, 58, 22) color:HEX(0x4ad6b0)];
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
    ShowTab(0);
    if (!LicDev()) LicBuildView(gPanel, 34);          // phủ màn hình nhập key cho tới khi key hợp lệ

    gBubble = [UIButton buttonWithType:UIButtonTypeCustom];
    gBubble.frame = CGRectMake(0, 0, 40, 40);
    gBubble.hidden = YES;
    gBubble.backgroundColor = HEX(0xe8b84a);
    gBubble.layer.cornerRadius = 20;
    gBubble.layer.borderWidth = 2;
    gBubble.layer.borderColor = HEX(0xe8b84a).CGColor;
    gBubble.clipsToBounds = YES;
    UIImage *bubbleImage = TplImage(@"_logo");
    if (bubbleImage) {
        UIImageView *bubbleLogo = [[UIImageView alloc] initWithImage:bubbleImage];
        bubbleLogo.frame = CGRectMake(2, 2, 36, 36);
        bubbleLogo.contentMode = UIViewContentModeScaleAspectFill;
        bubbleLogo.clipsToBounds = YES;
        bubbleLogo.layer.cornerRadius = 18;
        bubbleLogo.userInteractionEnabled = NO;
        [gBubble addSubview:bubbleLogo];
    }
    [gBubble addAction:[UIAction actionWithHandler:^(UIAction *a) { [ATMenu collapse:NO]; }] forControlEvents:UIControlEventTouchUpInside];
    [gBubble addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(pan:)]];
    [vc.view addSubview:gBubble];


    gOverlay.hidden = NO;       // không makeKey để không cướp focus của game
    [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *t) {
        UpdateCap(); gbTickCore();
        if (gTitleL) { NSString *tt = gbShowFps ? [NSString stringWithFormat:@"AutoTFT %dfps", gbFpsNow] : @"AutoTFT"; if (![gTitleL.text isEqualToString:tt]) gTitleL.text = tt; }
        if (gPanel.hidden) return;
        if (gbStatusL) { NSString *st = gbStatusText(); if (![gbStatusL.text isEqualToString:st]) gbStatusL.text = st; }                                                  // đang thu gọn thì khỏi cập nhật nhãn
        NSString *a = gGold >= 0 ? [NSString stringWithFormat:@"Vàng: %d", gGold] : @"Vàng: --", *b = [NSString stringWithFormat:@"Lăn: %d", gRolls], *c = [NSString stringWithFormat:@"Mua: %d", gBuys];
        if (![gChipGold.text isEqualToString:a]) gChipGold.text = a;
        if (![gChipRoll.text isEqualToString:b]) gChipRoll.text = b;
        if (![gChipBuy.text isEqualToString:c]) gChipBuy.text = c;
        if (gAILabel) { NSString *t = gAI ? (gAIInfo.length ? gAIInfo : @"Đang đọc...") : @"AI đang tắt"; if (![gAILabel.text isEqualToString:t]) gAILabel.text = t; }
        if (gCoachLabel) { NSString *t = gCoach ? (gCoachInfo.length ? gCoachInfo : @"AI Coach đang chờ dữ liệu đối thủ.") : @"AI Coach đang tắt"; if (![gCoachLabel.text isEqualToString:t]) gCoachLabel.text = t; }
    }];
}
@end

__attribute__((constructor)) static void init(void) {
    gLock = [NSObject new];
    cv::setNumThreads(1); gbInstall();                       // OpenCV không chiếm hết nhân CPU của game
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
