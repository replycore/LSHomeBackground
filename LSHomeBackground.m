// LSHomeBackground — LiveStore 首页背景图模块
// 宿主进程注入（开发者设置「向 LiveStore 自身加载模块」），客人进程不动作。
// 图片：Documents/background.jpg（.png/.jpeg 亦可）；三指长按首页，先确认再换图。
#import <UIKit/UIKit.h>
#import <PhotosUI/PhotosUI.h>
#import <objc/runtime.h>

static const NSInteger kLSBGImageTag = 0x4C534247; // "LSBG"
static const NSInteger kLSBGDimTag   = 0x4C534248;

static BOOL LSIsHostProcess(void) {
    return [[NSBundle mainBundle].bundleIdentifier hasPrefix:@"com.livestore.app"];
}

static NSString *LSDocumentsDir(void) {
    return NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
}

/// 文件日志 Documents/LSHomeBackground.log，追加写，srv 可发回定案。
static void LSFileLog(NSString *format, ...) NS_FORMAT_FUNCTION(1,2);
static void LSFileLog(NSString *format, ...) {
    va_list args; va_start(args, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    NSLog(@"[LSHomeBackground] %@", message);
    static NSDateFormatter *formatter;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        formatter = [NSDateFormatter new];
        formatter.dateFormat = @"yyyy-MM-dd HH:mm:ss.SSS";
    });
    NSString *line = [NSString stringWithFormat:@"%@ %@\n",
                      [formatter stringFromDate:[NSDate date]], message];
    NSString *path = [LSDocumentsDir() stringByAppendingPathComponent:@"LSHomeBackground.log"];
    NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath:path];
    if (!handle) {
        [line writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
        return;
    }
    [handle seekToEndOfFile];
    [handle writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
    [handle closeFile];
}

static NSString *LSBackgroundImagePath(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    for (NSString *name in @[@"background.jpg", @"background.jpeg", @"background.png"]) {
        NSString *path = [LSDocumentsDir() stringByAppendingPathComponent:name];
        if ([fm fileExistsAtPath:path]) return path;
    }
    return nil;
}

/// 背景图是否生效（文件存在）。constructor 初始化、apply 时刷新；
/// setBackgroundColor: 拦截只读此标志，不在热路径查文件。
static BOOL gLSBackgroundActive = NO;
/// setBackgroundColor: 拦截计数，激活时汇总记一行日志后清零。
static NSInteger gLSInterceptCount = 0;

static UIWindow *LSKeyWindow(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (window.isKeyWindow) return window;
        }
    }
    return UIApplication.sharedApplication.windows.firstObject;
}

/// 背景色 alpha（无背景色记 -1），供诊断日志。
static CGFloat LSBackgroundAlpha(UIView *view) {
    return view.backgroundColor ? CGColorGetAlpha(view.backgroundColor.CGColor) : -1;
}

/// 诊断：rootView 子树深度 ≤12 每层类名/frame/背景 alpha/hidden/tag/子视图数
/// 写文件日志。v4 日志证明深度 4 内全透明，不透明背景在 wrapper 之内更深层，
/// 故 v5 加深到 12 定位。
static void LSLogViewTree(UIView *view, NSInteger depth) {
    if (!view || depth > 12) return;
    NSMutableString *indent = [NSMutableString string];
    for (NSInteger i = 0; i < depth; i++) [indent appendString:@"  "];
    LSFileLog(@"%@%@ frame=%@ bgAlpha=%.2f hidden=%d tag=%ld subviews=%lu",
              indent, NSStringFromClass(view.class),
              NSStringFromCGRect(view.frame), LSBackgroundAlpha(view),
              view.hidden, (long)view.tag, (unsigned long)view.subviews.count);
    for (UIView *subview in view.subviews) LSLogViewTree(subview, depth + 1);
}

/// 精准清背景：递归 rootView 子树，清「全屏尺寸（≥根视图 95%）+ 纯色
/// 不透明（alpha>0.99）」且属以下三类之一的视图背景：
/// 1. 叶子视图（无子视图，SwiftUI 的 Color 背景，如 _UIGraphicsView）；
/// 2. 类名含 HostingView 的容器（v5 日志定案：NavigationStackHostingController
///    的 HostingView 全屏不透明、subviews=20，叶子规则清不到，仍盖图）；
/// 3. rootView 自身（_UIHostingView）。
/// 其他容器不清，防 v2/v3 清掉 UI 内容层。背景图/遮罩自身（tag）跳过。
/// 清了哪层记文件日志；容器清后继续递归子视图。
static void LSClearBackgrounds(UIView *view, UIView *rootView) {
    if (!view || view.tag == kLSBGImageTag || view.tag == kLSBGDimTag) return;
    CGSize rootSize = rootView.bounds.size;
    BOOL fullscreenOpaque =
        view.bounds.size.width >= rootSize.width * 0.95 &&
        view.bounds.size.height >= rootSize.height * 0.95 &&
        LSBackgroundAlpha(view) > 0.99;
    NSString *className = NSStringFromClass(view.class);
    NSString *category = nil;
    if (view == rootView) category = @"rootView";
    else if ([className containsString:@"HostingView"]) category = @"HostingView 容器";
    else if (view.subviews.count == 0) category = @"叶子";
    if (fullscreenOpaque && category) {
        LSFileLog(@"清背景(%@): %@ frame=%@ bgAlpha=%.2f subviews=%lu",
                  category, className,
                  NSStringFromCGRect(view.frame), LSBackgroundAlpha(view),
                  (unsigned long)view.subviews.count);
        view.backgroundColor = UIColor.clearColor;
        view.opaque = NO;
    }
    for (UIView *subview in view.subviews) {
        LSClearBackgrounds(subview, rootView);
    }
}

/// 背景图平均亮度：缩到 16x16 采样，相对亮度均值 0~1；失败返回 -1。
static CGFloat LSImageAverageLuminance(UIImage *image) {
    CGImageRef cg = image.CGImage;
    if (!cg) return -1;
    const size_t w = 16, h = 16;
    uint8_t pixels[w * h * 4];
    CGContextRef ctx = CGBitmapContextCreate(pixels, w, h, 8, w * 4,
        CGColorSpaceCreateDeviceRGB(),
        kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    if (!ctx) return -1;
    CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), cg);
    CGContextRelease(ctx);
    double sum = 0;
    for (size_t i = 0; i < w * h; i++) {
        sum += 0.2126 * pixels[i*4] + 0.7152 * pixels[i*4+1] + 0.0722 * pixels[i*4+2];
    }
    return (CGFloat)(sum / (w * h) / 255.0);
}

/// v10 根治白闪：不再切换 overrideUserInterfaceStyle。v7 按亮度切浅色
/// 触发 SwiftUI colorScheme 重绘、首页背景变白，补清延迟形成白闪；
/// v9 的 window pattern 只是掩盖，一并删除。只把旧版可能设过的值
/// 恢复 Unspecified 一次，之后永不触碰界面样式。
static void LSResetInterfaceStyleOnce(UIWindow *window) {
    static BOOL done = NO;
    if (done || !window || !window.rootViewController) return;
    window.overrideUserInterfaceStyle = UIUserInterfaceStyleUnspecified;
    window.rootViewController.overrideUserInterfaceStyle = UIUserInterfaceStyleUnspecified;
    done = YES;
    LSFileLog(@"界面样式: 已恢复 Unspecified（仅一次，之后不切换）");
}

/// 遮罩 alpha：浅图自动加黑色遮罩让白色应用名可读，不切界面样式。
/// 平均亮度 >0.55 时按亮度映射 0.55→0.25、1.0→0.5；深图不加。
/// Documents/background.dim 存在时强制至少 0.3。
static CGFloat LSDimAlphaForImage(UIImage *image, BOOL forced, CGFloat *outLuminance) {
    CGFloat luminance = image ? LSImageAverageLuminance(image) : -1;
    if (outLuminance) *outLuminance = luminance;
    CGFloat alpha = 0;
    if (luminance > 0.55) {
        alpha = 0.25 + (MIN(luminance, 1.0) - 0.55) / 0.45 * 0.25;
    }
    if (forced) alpha = MAX(alpha, 0.3);
    return alpha;
}

/// 按亮度增删/更新图片之上的黑色遮罩，并记录亮度与 alpha。
static void LSUpdateDimView(UIView *rootView, UIImageView *imageView, UIImage *image) {
    BOOL forced = [NSFileManager.defaultManager fileExistsAtPath:
                   [LSDocumentsDir() stringByAppendingPathComponent:@"background.dim"]];
    CGFloat luminance = -1;
    CGFloat alpha = LSDimAlphaForImage(image, forced, &luminance);
    UIView *dimView = [rootView viewWithTag:kLSBGDimTag];
    LSFileLog(@"遮罩: 平均亮度=%.3f alpha=%.3f forced=%d", luminance, alpha, forced);
    if (alpha <= 0) {
        [dimView removeFromSuperview];
        return;
    }
    if (!dimView) {
        dimView = [[UIView alloc] initWithFrame:rootView.bounds];
        dimView.tag = kLSBGDimTag;
        dimView.userInteractionEnabled = NO;
        dimView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    }
    dimView.backgroundColor = [UIColor.blackColor colorWithAlphaComponent:alpha];
    dimView.frame = rootView.bounds;
    [rootView insertSubview:dimView aboveSubview:imageView];
}

static void LSApplyBackground(void);

/// 补清背景：弹窗/picker/回前台触发 SwiftUI 重绘会恢复背景色盖图，
/// 已有背景图时幂等补清一次（不重复插图，只清背景+图置底）；
/// 图层若已被移除则重新 apply 插回。v11：回前台零延迟同步补清，
/// 且确保图层存在、置底、尺寸/可见性正常（只清背景不够，图层
/// 被重绘改过 frame/hidden/alpha 时清完仍露黑）。
static void LSReclearBackgrounds(void) {
    if (!LSIsHostProcess() || !LSBackgroundImagePath()) return;
    UIView *rootView = LSKeyWindow().rootViewController.view;
    if (!rootView) return;
    UIImageView *imageView = [rootView viewWithTag:kLSBGImageTag];
    if (!imageView || imageView.superview != rootView) {
        LSFileLog(@"补清: 背景图层不在 rootView，重新 apply");
        LSApplyBackground();
        return;
    }
    if (!imageView.image) {
        imageView.image = [UIImage imageWithContentsOfFile:LSBackgroundImagePath()];
        LSFileLog(@"补清: 背景图层图片为空，已重载");
    }
    imageView.frame = rootView.bounds;
    imageView.hidden = NO;
    imageView.alpha = 1.0;
    [rootView insertSubview:imageView atIndex:0];
    UIView *dimView = [rootView viewWithTag:kLSBGDimTag];
    if (dimView) {
        dimView.frame = rootView.bounds;
        dimView.hidden = NO;
        [rootView insertSubview:dimView aboveSubview:imageView];
    }
    LSClearBackgrounds(rootView, rootView);
}

/// 延迟补清，等弹窗关闭/SwiftUI 重绘完成后再清。
static void LSReclearBackgroundsAfter(NSTimeInterval delay) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ LSReclearBackgrounds(); });
}
static void LSReclearBackgroundsDelayed(void) {
    LSReclearBackgroundsAfter(0.35);
}

/// 背景图插 rootView 最底层，再精准清全屏不透明的叶子/HostingView 容器/
/// rootView 背景（见 LSClearBackgrounds），让图透出又不清掉 UI 内容。
/// 启动后只 apply 一次（见 LSApplyBackgroundOnce），选图后允许再 apply。
static void LSApplyBackground(void) {
    if (!LSIsHostProcess()) return;
    UIWindow *window = LSKeyWindow();
    UIView *rootView = window.rootViewController.view;
    NSString *path = LSBackgroundImagePath();
    LSFileLog(@"apply: path=%@ window=%@ rootVC=%@ rootView=%@",
              path,
              window ? NSStringFromClass(window.class) : @"nil",
              window.rootViewController ? NSStringFromClass(window.rootViewController.class) : @"nil",
              rootView ? NSStringFromClass(rootView.class) : @"nil");
    if (!window || !rootView) return;
    LSLogViewTree(rootView, 0);

    UIImage *image = path ? [UIImage imageWithContentsOfFile:path] : nil;
    UIImageView *imageView = [rootView viewWithTag:kLSBGImageTag];
    UIView *dimView = [rootView viewWithTag:kLSBGDimTag];
    // 清掉 v2 可能留在 window 层的旧背景/遮罩，避免盖住 UI
    for (UIView *subview in window.subviews) {
        if (subview.tag == kLSBGImageTag || subview.tag == kLSBGDimTag) {
            [subview removeFromSuperview];
        }
    }

    LSResetInterfaceStyleOnce(window);
    gLSBackgroundActive = image != nil;
    if (!image) {
        [imageView removeFromSuperview];
        [dimView removeFromSuperview];
        LSFileLog(@"遮罩: 无图 alpha=0.000");
        if (!path) LSFileLog(@"未找到 Documents/background.jpg，不显示背景");
        return;
    }

    if (!imageView) {
        imageView = [[UIImageView alloc] initWithFrame:rootView.bounds];
        imageView.tag = kLSBGImageTag;
        imageView.contentMode = UIViewContentModeScaleAspectFill;
        imageView.clipsToBounds = YES;
        imageView.userInteractionEnabled = NO;
        imageView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    }
    imageView.image = image;
    imageView.frame = rootView.bounds;
    [rootView insertSubview:imageView atIndex:0];

    // 浅图自动黑色遮罩（亮度映射），background.dim 可强制；不切界面样式
    LSUpdateDimView(rootView, imageView, image);
    LSClearBackgrounds(rootView, rootView);
    // SwiftUI 挂载/重绘可能恢复背景色，延迟补清一次
    LSReclearBackgroundsDelayed();
    LSFileLog(@"apply 完成: 图片插 rootView(%@) 最底层 index=0，清全屏不透明的叶子/HostingView 容器/rootView 背景",
              NSStringFromClass(rootView.class));
    LSLogViewTree(rootView, 0);
}

#pragma mark - 三指长按换图

@interface LSBackgroundPickerDelegate : NSObject <PHPickerViewControllerDelegate>
@end

@implementation LSBackgroundPickerDelegate
+ (instancetype)shared {
    static LSBackgroundPickerDelegate *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ instance = [LSBackgroundPickerDelegate new]; });
    return instance;
}
- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
    [picker dismissViewControllerAnimated:YES completion:^{
        LSReclearBackgroundsDelayed();
    }];
    PHPickerResult *result = results.firstObject;
    if (!result) return;
    [result.itemProvider loadObjectOfClass:UIImage.class completionHandler:^(id<NSItemProviderReading> object, NSError *error) {
        if (![object isKindOfClass:UIImage.class]) {
            LSFileLog(@"读取所选图片失败: %@", error);
            return;
        }
        NSData *jpeg = UIImageJPEGRepresentation((UIImage *)object, 0.9);
        NSString *path = [LSDocumentsDir() stringByAppendingPathComponent:@"background.jpg"];
        // 先删旧的 png/jpeg，避免优先级读到旧图
        for (NSString *name in @[@"background.jpeg", @"background.png"]) {
            [NSFileManager.defaultManager removeItemAtPath:
             [LSDocumentsDir() stringByAppendingPathComponent:name] error:nil];
        }
        NSError *writeError = nil;
        if (![jpeg writeToFile:path options:NSDataWritingAtomic error:&writeError]) {
            LSFileLog(@"保存背景图失败: %@", writeError);
            return;
        }
        dispatch_async(dispatch_get_main_queue(), ^{ LSApplyBackground(); });
    }];
}
@end

@interface LSBackgroundGestureTarget : NSObject
@end

@implementation LSBackgroundGestureTarget
+ (instancetype)shared {
    static LSBackgroundGestureTarget *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ instance = [LSBackgroundGestureTarget new]; });
    return instance;
}
- (void)handleThreeFingerLongPress:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateBegan) return;
    UIViewController *root = LSKeyWindow().rootViewController;
    if (!root || root.presentedViewController) return;
    // 呈现前先补清，背景保持自定义图
    LSReclearBackgrounds();
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:@"是否更换背景图？"
                         message:nil
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消"
                                              style:UIAlertActionStyleCancel
                                            handler:^(UIAlertAction *action) {
        LSReclearBackgroundsDelayed();
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"更换"
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        PHPickerConfiguration *config = [[PHPickerConfiguration alloc] init];
        config.selectionLimit = 1;
        config.filter = [PHPickerFilter imagesFilter];
        PHPickerViewController *picker = [[PHPickerViewController alloc] initWithConfiguration:config];
        picker.delegate = [LSBackgroundPickerDelegate shared];
        LSReclearBackgrounds();
        [root presentViewController:picker animated:YES completion:nil];
    }]];
    [root presentViewController:alert animated:YES completion:^{
        // 弹窗触发的重绘可能已恢复背景色，补清让背景保持
        LSReclearBackgroundsDelayed();
    }];
}
@end

static void LSInstallGesture(void) {
    UIWindow *window = LSKeyWindow();
    if (!window) return;
    for (UIGestureRecognizer *g in window.gestureRecognizers) {
        if ([g isKindOfClass:UILongPressGestureRecognizer.class] &&
            ((UILongPressGestureRecognizer *)g).numberOfTouchesRequired == 3) return;
    }
    UILongPressGestureRecognizer *gesture = [[UILongPressGestureRecognizer alloc]
        initWithTarget:[LSBackgroundGestureTarget shared]
                action:@selector(handleThreeFingerLongPress:)];
    gesture.numberOfTouchesRequired = 3;
    gesture.minimumPressDuration = 0.6;
    gesture.cancelsTouchesInView = NO;
    [window addGestureRecognizer:gesture];
}

#pragma mark - Hook

/// v12 根治闪烁：scene 激活（切多任务/下拉通知栏/回桌面再进）时
/// SwiftUI 重绘把全屏不透明背景色恢复，事后补清永远慢一帧、闪一下。
/// 改为在源头拦截 UIView setBackgroundColor:：背景图生效期间，目标
/// 视图全屏（≥窗口 95%）且属 HostingView 容器或叶子 _UIGraphicsView、
/// 新色不透明（alpha>0.99）时强制改 clear，不让它恢复；其余原样放行。
/// 无图不拦截。快速判序：生效标志→新色 alpha→尺寸→tag→类名，
/// 普通小视图在尺寸一步即放行，不查类名。直接调 orig IMP，无递归。
static void (*orig_setBackgroundColor)(id, SEL, UIColor *);
static void hooked_setBackgroundColor(id self, SEL _cmd, UIColor *color) {
    if (gLSBackgroundActive && color &&
        CGColorGetAlpha(color.CGColor) > 0.99) {
        UIView *view = (UIView *)self;
        CGSize refSize = view.window ? view.window.bounds.size
                                     : UIScreen.mainScreen.bounds.size;
        if (view.bounds.size.width >= refSize.width * 0.95 &&
            view.bounds.size.height >= refSize.height * 0.95 &&
            view.tag != kLSBGImageTag && view.tag != kLSBGDimTag) {
            NSString *className = NSStringFromClass(view.class);
            if ([className containsString:@"HostingView"] ||
                ([className containsString:@"_UIGraphicsView"] &&
                 view.subviews.count == 0)) {
                gLSInterceptCount++;
                orig_setBackgroundColor(self, _cmd, UIColor.clearColor);
                view.opaque = NO;
                return;
            }
        }
    }
    orig_setBackgroundColor(self, _cmd, color);
}

/// 启动后只 apply 一次，去掉 viewDidAppear/窗口通知反复 apply 的层级竞态；
/// 选图保存后直接调 LSApplyBackground 再 apply 一次。
static void LSApplyBackgroundOnce(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{ LSApplyBackground(); });
}

/// 冷启动提前 apply：窗口一显示立即 apply，不等变 key 通知/延迟；
/// 0.3s/0.8s 补清保留。不设 pattern、不切界面样式（v10 根治白闪）。
static void (*orig_makeKeyAndVisible)(id, SEL);
static void hooked_makeKeyAndVisible(id self, SEL _cmd) {
    if (LSIsHostProcess()) {
        LSResetInterfaceStyleOnce((UIWindow *)self);
        LSFileLog(@"makeKeyAndVisible: 显示后立即 apply");
    }
    orig_makeKeyAndVisible(self, _cmd);
    if (LSIsHostProcess()) {
        LSApplyBackgroundOnce();
        LSInstallGesture();
        LSReclearBackgroundsAfter(0.3);
        LSReclearBackgroundsAfter(0.8);
    }
}

static void (*orig_viewDidAppear)(id, SEL, BOOL);
static void hooked_viewDidAppear(id self, SEL _cmd, BOOL animated) {
    orig_viewDidAppear(self, _cmd, animated);
    if (LSIsHostProcess() && self == LSKeyWindow().rootViewController) {
        LSInstallGesture();
        // v11：返回首页/弹窗关闭后立即同步补清（零延迟，防先露黑/
        // 原背景），0.35s 后再补一次防 SwiftUI 重绘恢复背景色
        LSReclearBackgrounds();
        LSReclearBackgroundsDelayed();
    }
}

__attribute__((constructor))
static void LSHomeBackgroundInit(void) {
    if (!LSIsHostProcess()) return;
    gLSBackgroundActive = LSBackgroundImagePath() != nil;
    Method bgMethod = class_getInstanceMethod(UIView.class, @selector(setBackgroundColor:));
    orig_setBackgroundColor = (void *)method_getImplementation(bgMethod);
    method_setImplementation(bgMethod, (IMP)hooked_setBackgroundColor);
    Method method = class_getInstanceMethod(UIViewController.class, @selector(viewDidAppear:));
    orig_viewDidAppear = (void *)method_getImplementation(method);
    method_setImplementation(method, (IMP)hooked_viewDidAppear);
    Method mkMethod = class_getInstanceMethod(UIWindow.class, @selector(makeKeyAndVisible));
    orig_makeKeyAndVisible = (void *)method_getImplementation(mkMethod);
    method_setImplementation(mkMethod, (IMP)hooked_makeKeyAndVisible);

    [[NSNotificationCenter defaultCenter]
        addObserverForName:UIWindowDidBecomeKeyNotification object:nil
                     queue:NSOperationQueue.mainQueue
                usingBlock:^(NSNotification *note) {
                    // 冷启动防闪：窗口一变 key 立即 apply，不等 0.8s；
                    // SwiftUI 挂载后可能恢复背景色，0.3s/0.8s 各补清一次
                    LSApplyBackgroundOnce();
                    LSInstallGesture();
                    LSReclearBackgroundsAfter(0.3);
                    LSReclearBackgroundsAfter(0.8);
                }];
    // 划后台再回来 SwiftUI 重绘恢复背景色盖图。v11：回前台立即
    // 同步补清（零延迟，v10 只延迟 0.2s 补清，期间露黑约 1 秒），
    // 0.2s 后再补一次防重绘在通知后才完成恢复背景色
    for (NSString *name in @[UIApplicationWillEnterForegroundNotification,
                             UIApplicationDidBecomeActiveNotification]) {
        [[NSNotificationCenter defaultCenter]
            addObserverForName:name object:nil
                         queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification *note) {
                        LSFileLog(@"激活(%@): setBackgroundColor 拦截 %ld 次（自上次汇总）",
                                  note.name, (long)gLSInterceptCount);
                        gLSInterceptCount = 0;
                        LSReclearBackgrounds();
                        LSReclearBackgroundsAfter(0.2);
                    }];
    }
    // 兜底：窗口变 key 通知若已错过，0.8s 后 apply 一次并补清
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
                       LSApplyBackgroundOnce();
                       LSInstallGesture();
                       LSReclearBackgroundsAfter(0.2);
                   });
    LSFileLog(@"已加载（宿主进程），窗口变 key 立即 apply，0.3s/0.8s 补清");
}
