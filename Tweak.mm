// AutoTFT iOS – dylib tiêm vào TFT (không cần Substrate: dùng method swizzling thuần runtime)
#ifdef __cplusplus
#import <opencv2/opencv.hpp>
#endif
#import <UIKit/UIKit.h>
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#import <Vision/Vision.h>
#import <objc/runtime.h>
#include <map>
#include <string>
#include <vector>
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
static NSMutableDictionary *gCfg;

static NSString *dir(void) {
    NSString *d = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject stringByAppendingPathComponent:@"AutoTFT"];
    [[NSFileManager defaultManager] createDirectoryAtPath:[d stringByAppendingPathComponent:@"templates"] withIntermediateDirectories:YES attributes:nil error:nil];
    return d;
}
static CGRect R(NSArray *a) { return CGRectMake([a[0] doubleValue], [a[1] doubleValue], [a[2] doubleValue], [a[3] doubleValue]); }

static void loadConfig(void) {
    NSString *p = [dir() stringByAppendingPathComponent:@"config.json"];
    if (![[NSFileManager defaultManager] fileExistsAtPath:p]) {
        // Mặc định đổi từ ROI PC 1920x1080 -> tỉ lệ. PHẢI chỉnh lại theo UI mobile (dùng nút SNAP).
        NSDictionary *def = @{
            @"slots": @[@[@0.2505,@0.860,@0.1036,@0.131], @[@0.3542,@0.860,@0.1036,@0.131], @[@0.4578,@0.860,@0.1036,@0.131],
                        @[@0.5615,@0.860,@0.1036,@0.131], @[@0.6651,@0.860,@0.1036,@0.131]],
            @"gold": @[@0.4948,@0.819,@0.0313,@0.023],
            @"reroll": @[@0.10, @0.90],
            @"champions": @[],
            @"threshold": @0.65, @"margin": @0.04, @"sleep": @0.05, @"rerollCooldown": @0.35,
            @"economy": @NO, @"minGold": @56, @"compsURL": @"" };
        [[NSJSONSerialization dataWithJSONObject:def options:NSJSONWritingPrettyPrinted error:nil] writeToFile:p atomically:YES];
    }
    NSDictionary *c = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:p] options:0 error:nil];
    gCfg = [c mutableCopy];
    NSMutableArray *s = [NSMutableArray array];
    for (NSArray *a in c[@"slots"]) [s addObject:[NSValue valueWithCGRect:R(a)]];
    gSlots = s; gGoldROI = R(c[@"gold"]);
    gRerollPt = CGPointMake([c[@"reroll"][0] doubleValue], [c[@"reroll"][1] doubleValue]);
    gChamps = c[@"champions"] ?: @[];
    gThreshold = [c[@"threshold"] doubleValue]; gMargin = [c[@"margin"] doubleValue];
    gSleep = [c[@"sleep"] doubleValue]; gRerollCD = [c[@"rerollCooldown"] doubleValue];
    gEconomy = [c[@"economy"] boolValue]; gMinGold = [c[@"minGold"] intValue];
}

// ---------- chụp frame Metal ----------
static id<MTLTexture> gCur, gPrev;
static NSObject *gLock;
static IMP gOrigNext;

static id swz_nextDrawable(CAMetalLayer *self, SEL _cmd) {
    self.framebufferOnly = NO;                      // cho phép getBytes
    id<CAMetalDrawable> d = ((id (*)(id, SEL))gOrigNext)(self, _cmd);
    @synchronized (gLock) { gPrev = gCur; gCur = d.texture; }   // đọc frame trước (đã vẽ xong)
    return d;
}

// Lấy vùng chữ nhật (tỉ lệ 0..1) ra cv::Mat BGR
static bool grab(CGRect n, cv::Mat &out) {
    id<MTLTexture> t; @synchronized (gLock) { t = gPrev ?: gCur; }
    if (!t || t.storageMode == MTLStorageModePrivate) return false;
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
    NSString *p = [[dir() stringByAppendingPathComponent:@"templates"] stringByAppendingPathComponent:[name stringByAppendingString:@".png"]];
    cv::Mat m = cv::imread(p.UTF8String, cv::IMREAD_COLOR);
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

// ---------- vòng lặp chính ----------
static volatile BOOL gBuyOn = NO, gRollOn = NO;
static volatile int gRolls = 0, gBuys = 0, gGold = -1;
static double gBusyUntil[5], gNextReroll = 0;
static NSTimeInterval now_(void) { return NSProcessInfo.processInfo.systemUptime; }

// Trả về số ô vừa click
static int scanAndBuy(void) {
    int bought = 0; size_t n = MIN(gSlots.count, 5u);
    for (size_t i = 0; i < n; i++) {
        if (now_() < gBusyUntil[i]) continue;                 // ô đang chờ xác nhận mua
        CGRect r = gSlots[i].CGRectValue; cv::Mat slot;
        if (!grab(r, slot)) continue;
        double best = -1, second = -1; NSString *bn = nil;
        for (NSString *c in gChamps) {
            double v = score(slot, tpl(c));
            if (v > best) { second = best; best = v; bn = c; } else if (v > second) second = v;
        }
        bool ok = bn && best >= gThreshold && !(second >= 0 && best - second < gMargin);
        if (ok) {
            tapNorm(CGPointMake(CGRectGetMidX(r), CGRectGetMidY(r)));
            gBusyUntil[i] = now_() + 0.4; bought++; gBuys++;
            NSLog(@"[AutoTFT] buy %@ slot %zu score %.2f", bn, i, best);
        }
    }
    return bought;
}

static void loop(void) {
    while (1) {
        if ((!gBuyOn && !gRollOn) || !gChamps.count) { usleep(100000); continue; }
        @autoreleasepool {
            if (gBuyOn) scanAndBuy();
            if (gRollOn && now_() >= gNextReroll) {
                bool pending = false; for (int i = 0; i < 5; i++) if (now_() < gBusyUntil[i]) pending = true;
                bool canRoll = !pending;
                if (gEconomy) { int g = readGold(); gGold = g; if (g <= gMinGold) canRoll = false; }
                if (canRoll) { tapNorm(gRerollPt); gRolls++; gNextReroll = now_() + gRerollCD; }
            }
        }
        usleep((useconds_t)(gSleep * 1e6));
    }
}

// ---------- lưu config / dữ liệu đội hình ----------
static NSMutableArray<NSDictionary *> *gComps;
static void saveConfig(void) {
    if (!gCfg) return;
    gCfg[@"champions"] = gChamps ?: @[];
    gCfg[@"threshold"] = @(gThreshold); gCfg[@"sleep"] = @(gSleep); gCfg[@"rerollCooldown"] = @(gRerollCD);
    gCfg[@"economy"] = @(gEconomy); gCfg[@"minGold"] = @(gMinGold);
    [[NSJSONSerialization dataWithJSONObject:gCfg options:NSJSONWritingPrettyPrinted error:nil] writeToFile:[dir() stringByAppendingPathComponent:@"config.json"] atomically:YES];
}
// comps.json: [{"name":"True Damage","champions":["Kennen","Ekko",...]}, ...]
static void loadComps(void) {
    NSString *p = [dir() stringByAppendingPathComponent:@"comps.json"];
    if (![[NSFileManager defaultManager] fileExistsAtPath:p]) {
        NSArray *sample = @[
            @{@"name": @"True Damage", @"champions": @[@"Kennen", @"Ekko", @"Senna", @"Braum", @"Leona", @"Yasuo", @"Akali", @"MissFortune"]},
            @{@"name": @"Đồ Tể", @"champions": @[@"Kayn", @"Camille", @"Briar", @"KSante", @"Viego", @"Garen", @"Yasuo", @"Yone"]}];
        [[NSJSONSerialization dataWithJSONObject:sample options:NSJSONWritingPrettyPrinted error:nil] writeToFile:p atomically:YES];
    }
    id j = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:p] options:0 error:nil];
    gComps = [j isKindOfClass:NSArray.class] ? [j mutableCopy] : [NSMutableArray array];
}
// Tải comps.json từ URL do bạn đặt trong config.json ("compsURL"), xem README
static void fetchComps(void (^done)(NSString *msg)) {
    NSString *u = gCfg[@"compsURL"];
    if (!u.length) { done(@"Chưa đặt compsURL trong config.json"); return; }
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
static const CGFloat kW = 360, kH = 226;
static UIView *gPanel, *gContent, *gHeader;
static UIButton *gBubble;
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

static UIView *CompCard(NSDictionary *c, NSInteger i) {
    NSArray *ch = c[@"champions"] ?: @[]; BOOL sel = [gChamps isEqualToArray:ch];
    UIStackView *top = HStack(6);
    UILabel *num = L([NSString stringWithFormat:@"#%ld", (long)i + 1], 11, HEX(0xe8b84a), UIFontWeightMedium);
    UILabel *nm = L(c[@"name"], 13, HEX(0xf2f2f2), UIFontWeightMedium); nm.numberOfLines = 1;
    UIButton *pick = Pill(sel ? @"Đã chọn" : @"Chọn", sel ? HEX(0x4ad6b0) : HEX(0xe8b84a), ^{
        gChamps = [ch copy]; saveConfig(); Toast([NSString stringWithFormat:@"Auto Mua: %lu tướng", (unsigned long)ch.count]); Reload();
    });
    [top addArrangedSubview:num]; [top addArrangedSubview:nm]; [top addArrangedSubview:pick];
    UIStackView *icons = HStack(3);
    for (NSString *n in [ch subarrayWithRange:NSMakeRange(0, MIN(ch.count, 9u))]) {
        NSString *p = [[dir() stringByAppendingPathComponent:@"templates"] stringByAppendingPathComponent:[n stringByAppendingString:@".png"]];
        UIImageView *iv = [[UIImageView alloc] initWithImage:[UIImage imageWithContentsOfFile:p]];
        iv.contentMode = UIViewContentModeScaleAspectFill; iv.clipsToBounds = YES; iv.layer.cornerRadius = 13; iv.backgroundColor = HEX(0x2c364a);
        [iv.widthAnchor constraintEqualToConstant:26].active = YES; [iv.heightAnchor constraintEqualToConstant:26].active = YES;
        [icons addArrangedSubview:iv];
    }
    UIView *sp = [UIView new]; [icons addArrangedSubview:sp];
    UIStackView *col = VStack(5); [col addArrangedSubview:top]; [col addArrangedSubview:icons];
    [col addArrangedSubview:L([ch componentsJoinedByString:@" · "], 10, HEX(0x8b94a7), UIFontWeightRegular)];
    return Card(col);
}

static UIView *BuildPage(NSInteger i) {
    if (i == 0) return PageWith(@[
        RowSwitch(@"Auto Roll", @"Tự lăn shop liên tục", gRollOn, ^(BOOL on) { gRollOn = on; }),
        RowSwitch(@"Tiết kiệm vàng", @"Dừng lăn khi vàng thấp hơn mốc bên dưới", gEconomy, ^(BOOL on) { gEconomy = on; saveConfig(); }),
        RowSlider(@"Mốc vàng giữ lại", 0, 100, gMinGold, @"%.0f", ^(float v) { gMinGold = (int)v; saveConfig(); }),
        RowSlider(@"Độ trễ giữa 2 lần lăn (giây)", 0.1, 1.5, gRerollCD, @"%.2f", ^(float v) { gRerollCD = v; saveConfig(); })]);
    if (i == 1) {
        UIStackView *c = VStack(5);
        [c addArrangedSubview:L([NSString stringWithFormat:@"Tướng đang mua (%lu)", (unsigned long)gChamps.count], 13, HEX(0xf2f2f2), UIFontWeightMedium)];
        [c addArrangedSubview:L(gChamps.count ? [gChamps componentsJoinedByString:@" · "] : @"Chưa chọn. Vào tab Đội Hình để chọn.", 11, HEX(0x8b94a7), UIFontWeightRegular)];
        [c addArrangedSubview:Pill(@"Xoá hết", HEX(0xe24b4a), ^{ gChamps = @[]; saveConfig(); Reload(); })];
        return PageWith(@[
            RowSwitch(@"Auto Mua", @"Tự mua tướng khớp trong shop", gBuyOn, ^(BOOL on) { gBuyOn = on; }),
            RowSlider(@"Độ khớp ảnh", 0.5, 0.9, gThreshold, @"%.2f", ^(float v) { gThreshold = v; saveConfig(); }),
            RowSlider(@"Chu kỳ quét (giây)", 0.02, 0.3, gSleep, @"%.2f", ^(float v) { gSleep = v; saveConfig(); }),
            Card(c)]);
    }
    if (i == 2) {
        UIStackView *hd = VStack(3);
        UIStackView *r = HStack(6);
        [r addArrangedSubview:L([NSString stringWithFormat:@"★ Đội Hình Mẫu (%lu)", (unsigned long)gComps.count], 13, HEX(0xe8b84a), UIFontWeightMedium)];
        [r addArrangedSubview:Pill(@"Cập nhật", HEX(0x4ad6b0), ^{ Toast(@"Đang tải…"); fetchComps(^(NSString *m) { Toast(m); Reload(); }); })];
        [hd addArrangedSubview:r];
        [hd addArrangedSubview:L(@"Chạm Chọn để thay toàn bộ Auto Mua", 10, HEX(0x8b94a7), UIFontWeightRegular)];
        NSMutableArray *items = [NSMutableArray arrayWithObject:Card(hd)];
        for (NSInteger k = 0; k < (NSInteger)gComps.count; k++) [items addObject:CompCard(gComps[k], k)];
        return PageWith(items);
    }
    UIStackView *c = VStack(6);
    [c addArrangedSubview:L(@"Công cụ căn chỉnh", 13, HEX(0xf2f2f2), UIFontWeightMedium)];
    [c addArrangedSubview:L(@"SNAP lưu toàn màn hình ra Documents/AutoTFT/frame.png để chỉnh vùng shop và cắt ảnh tướng.", 10, HEX(0x8b94a7), UIFontWeightRegular)];
    UIStackView *b = HStack(8);
    [b addArrangedSubview:Pill(@"SNAP", HEX(0xe8b84a), ^{ snap(); Toast(@"Đã lưu frame.png"); })];
    [b addArrangedSubview:Pill(@"Nạp lại config", HEX(0x4ad6b0), ^{ loadConfig(); loadComps(); gTpl.clear(); Toast(@"Đã nạp lại"); Reload(); })];
    [b addArrangedSubview:[UIView new]];
    [c addArrangedSubview:b];
    return PageWith(@[Card(c)]);
}

static void ShowTab(NSInteger i) {
    for (NSInteger k = 0; k < 4; k++) {
        gPages[k].hidden = (k != i); BOOL on = (k == i);
        gTabs[k].backgroundColor = on ? HEX(0x262f44) : UIColor.clearColor;
        [gTabs[k] setTitleColor:on ? HEX(0xf2f2f2) : HEX(0x8b94a7) forState:UIControlStateNormal];
    }
}
static void Reload(void) {
    for (NSInteger k = 0; k < 4; k++) {
        UIView *old = gPages[k], *nw = BuildPage(k);
        nw.frame = gContent.bounds; nw.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight; nw.hidden = old.hidden;
        [gContent insertSubview:nw aboveSubview:old]; [old removeFromSuperview]; gPages[k] = nw;
    }
    [gContent bringSubviewToFront:gToast];
}

@interface ATMenu : NSObject
+ (void)setup;
@end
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
    gPanel.hidden = c; gBubble.hidden = !c;
}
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
    UILabel *title = L(@"◈ AutoTFT", 14, HEX(0xf2f2f2), UIFontWeightSemibold); title.frame = CGRectMake(12, 7, 120, 20); [gHeader addSubview:title];
    gChipGold = [self chip:CGRectMake(138, 6, 62, 22) color:HEX(0xe8b84a)];
    gChipRoll = [self chip:CGRectMake(204, 6, 54, 22) color:HEX(0xf2f2f2)];
    gChipBuy  = [self chip:CGRectMake(262, 6, 58, 22) color:HEX(0x4ad6b0)];
    for (UIView *v in @[gChipGold, gChipRoll, gChipBuy]) [gHeader addSubview:v];
    UIButton *mn = Pill(@"–", HEX(0x8b94a7), ^{ [ATMenu collapse:YES]; }); mn.frame = CGRectMake(kW - 36, 6, 28, 22); mn.contentEdgeInsets = UIEdgeInsetsZero;
    [gHeader addSubview:mn];

    NSArray *names = @[@"⚡ Auto Roll", @"◈ Auto Mua", @"★ Đội Hình", @"⚙ Cài Đặt"]; NSMutableArray *tabs = [NSMutableArray array];
    for (NSInteger i = 0; i < 4; i++) { UIButton *b = [self tab:names[i] y:40 + i * 34 idx:i]; [gPanel addSubview:b]; [tabs addObject:b]; }
    gTabs = tabs;
    UIButton *tg = [UIButton buttonWithType:UIButtonTypeCustom]; tg.frame = CGRectMake(6, kH - 36, 76, 28);
    [tg setTitle:@"Thu gọn" forState:UIControlStateNormal]; [tg setTitleColor:HEX(0xf2f2f2) forState:UIControlStateNormal];
    tg.titleLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium]; tg.backgroundColor = HEX(0x1b2232); tg.layer.cornerRadius = 8;
    [tg addAction:[UIAction actionWithHandler:^(UIAction *a) { [ATMenu collapse:YES]; }] forControlEvents:UIControlEventTouchUpInside];
    [gPanel addSubview:tg];

    gContent = [[UIView alloc] initWithFrame:CGRectMake(88, 38, kW - 94, kH - 44)]; gContent.clipsToBounds = YES; [gPanel addSubview:gContent];
    gPages = [NSMutableArray array];
    for (NSInteger k = 0; k < 4; k++) { UIView *p = BuildPage(k); p.frame = gContent.bounds; p.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight; [gContent addSubview:p]; [gPages addObject:p]; }
    gToast = L(@"", 11, HEX(0x141a26), UIFontWeightMedium); gToast.numberOfLines = 1; gToast.backgroundColor = HEX(0xe8b84a);
    gToast.layer.cornerRadius = 8; gToast.clipsToBounds = YES; gToast.hidden = YES; gToast.frame = CGRectMake(8, gContent.bounds.size.height - 26, gContent.bounds.size.width - 16, 22);
    gToast.textAlignment = NSTextAlignmentCenter; [gContent addSubview:gToast];
    ShowTab(2);

    gBubble = [UIButton buttonWithType:UIButtonTypeCustom]; gBubble.frame = CGRectMake(0, 0, 40, 40); gBubble.hidden = YES;
    gBubble.backgroundColor = HEX(0xe8b84a); gBubble.layer.cornerRadius = 20; [gBubble setTitle:@"T" forState:UIControlStateNormal];
    [gBubble setTitleColor:HEX(0x141a26) forState:UIControlStateNormal]; gBubble.titleLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightBold];
    [gBubble addAction:[UIAction actionWithHandler:^(UIAction *a) { [ATMenu collapse:NO]; }] forControlEvents:UIControlEventTouchUpInside];
    [gBubble addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(pan:)]];
    [vc.view addSubview:gBubble];

    gOverlay.hidden = NO;       // không makeKey để không cướp focus của game
    [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *t) {
        gChipGold.text = gGold >= 0 ? [NSString stringWithFormat:@"Vàng: %d", gGold] : @"Vàng: --";
        gChipRoll.text = [NSString stringWithFormat:@"Roll: %d", gRolls]; gChipBuy.text = [NSString stringWithFormat:@"Mua: %d", gBuys];
    }];
}
@end

__attribute__((constructor)) static void init(void) {
    gLock = [NSObject new];
    Method m = class_getInstanceMethod(CAMetalLayer.class, @selector(nextDrawable));
    gOrigNext = method_setImplementation(m, (IMP)swz_nextDrawable);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        loadConfig(); loadComps(); [ATMenu setup];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ loop(); });
    });
}
