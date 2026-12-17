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

/// 按背景亮度设界面样式让应用名自动反色：浅图 Light（深色字），
/// 深图 Dark（浅色字），无图恢复 Unspecified。
static void LSApplyInterfaceStyle(UIWindow *window, UIImage *image) {
    UIUserInterfaceStyle style = UIUserInterfaceStyleUnspecified;
    CGFloat luminance = image ? LSImageAverageLuminance(image) : -1;
    if (image && luminance >= 0) {
        style = luminance > 0.55 ? UIUserInterfaceStyleLight : UIUserInterfaceStyleDark;
    }
    window.overrideUserInterfaceStyle = style;
    window.rootViewController.overrideUserInterfaceStyle = style;
    LSFileLog(@"界面样式: 平均亮度=%.3f style=%ld（0=Unspecified 1=Light 2=Dark）",
              luminance, (long)style);
}

/// window 背景设为背景图 pattern（aspectFill 缩放到窗口尺寸渲染）：
/// 弹窗/重绘/冷启动间隙露的是图不是纯白。无图恢复 nil。
static void LSSetWindowPatternBackground(UIWindow *window, UIImage *image) {
    if (!window) return;
    if (!image) {
        window.backgroundColor = nil;
        LSFileLog(@"window pattern 背景: 无图，恢复 nil");
        return;
    }
    CGSize size = window.bounds.size;
    if (size.width < 1 || size.height < 1) size = UIScreen.mainScreen.bounds.size;
    UIGraphicsBeginImageContextWithOptions(size, YES, UIScreen.mainScreen.scale);
    CGFloat scale = MAX(size.width / image.size.width, size.height / image.size.height);
    CGSize drawSize = CGSizeMake(image.size.width * scale, image.size.height * scale);
    [image drawInRect:CGRectMake((size.width - drawSize.width) / 2,
                                 (size.height - drawSize.height) / 2,
                                 drawSize.width, drawSize.height)];
    UIImage *rendered = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    window.backgroundColor = rendered ? [UIColor colorWithPatternImage:rendered] : nil;
    LSFileLog(@"window pattern 背景: 已设 %@ rendered=%@",
              NSStringFromCGSize(size), rendered ? @"ok" : @"nil");
}

static void LSApplyBackground(void);

/// 补清背景：弹窗/picker/回前台触发 SwiftUI 重绘会恢复背景色盖图，
/// 已有背景图时幂等补清一次（不重复插图，只清背景+图置底）；
/// 图层若已被移除则重新 apply 插回。
static void LSReclearBackgrounds(void) {
    if (!LSIsHostProcess() || !LSBackgroundImagePath()) return;
    UIView *rootView = LSKeyWindow().rootViewController.view;
    if (!rootView) return;
    UIImageView *imageView = [rootView viewWithTag:kLSBGImageTag];
    if (!imageView) {
        LSFileLog(@"补清: 背景图层不在，重新 apply");
        LSApplyBackground();
        return;
    }
    [rootView insertSubview:imageView atIndex:0];
    if (!LSKeyWindow().backgroundColor) {
        NSString *path = LSBackgroundImagePath();
        LSSetWindowPatternBackground(LSKeyWindow(),
            path ? [UIImage imageWithContentsOfFile:path] : nil);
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

    if (!image) {
        LSSetWindowPatternBackground(window, nil);
        LSApplyInterfaceStyle(window, nil);
        [imageView removeFromSuperview];
        [dimView removeFromSuperview];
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

    // 可选深色遮罩：Documents/background.dim 文件存在时加 0.3 黑遮罩
    BOOL dim = [NSFileManager.defaultManager fileExistsAtPath:
                [LSDocumentsDir() stringByAppendingPathComponent:@"background.dim"]];
    if (dim) {
        if (!dimView) {
            dimView = [[UIView alloc] initWithFrame:rootView.bounds];
            dimView.tag = kLSBGDimTag;
            dimView.backgroundColor = [UIColor.blackColor colorWithAlphaComponent:0.3];
            dimView.userInteractionEnabled = NO;
            dimView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        }
        dimView.frame = rootView.bounds;
        [rootView insertSubview:dimView aboveSubview:imageView];
    } else if (dimView) {
        [dimView removeFromSuperview];
    }

    LSSetWindowPatternBackground(window, image);
    LSApplyInterfaceStyle(window, image);
    LSClearBackgrounds(rootView, rootView);
    // 样式切换可能触发 SwiftUI 重绘恢复背景色，延迟补清一次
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
    // 呈现前先补清，防弹窗重绘间隙闪纯白（window pattern 兜底）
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
        picker.overrideUserInterfaceStyle = root.overrideUserInterfaceStyle;
        LSReclearBackgrounds();
        [root presentViewController:picker animated:YES completion:nil];
    }]];
    alert.overrideUserInterfaceStyle = root.overrideUserInterfaceStyle;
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

/// 启动后只 apply 一次，去掉 viewDidAppear/窗口通知反复 apply 的层级竞态；
/// 选图保存后直接调 LSApplyBackground 再 apply 一次。
static void LSApplyBackgroundOnce(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{ LSApplyBackground(); });
}

/// 冷启动防闪：窗口显示前同步设 pattern 背景，显示后立即 apply，
/// 不等变 key 通知/延迟；0.3s/0.8s 补清保留。
static void (*orig_makeKeyAndVisible)(id, SEL);
static void hooked_makeKeyAndVisible(id self, SEL _cmd) {
    if (LSIsHostProcess()) {
        NSString *path = LSBackgroundImagePath();
        UIImage *image = path ? [UIImage imageWithContentsOfFile:path] : nil;
        LSSetWindowPatternBackground((UIWindow *)self, image);
        LSFileLog(@"makeKeyAndVisible: 显示前已设 pattern（image=%@）",
                  image ? @"有" : @"无");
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
        // 返回首页/弹窗关闭后 SwiftUI 重绘可能恢复背景色，补清一次
        LSReclearBackgroundsDelayed();
    }
}

__attribute__((constructor))
static void LSHomeBackgroundInit(void) {
    if (!LSIsHostProcess()) return;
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
    // 划后台再回来 SwiftUI 重绘恢复背景色盖图，回前台补清
    for (NSString *name in @[UIApplicationWillEnterForegroundNotification,
                             UIApplicationDidBecomeActiveNotification]) {
        [[NSNotificationCenter defaultCenter]
            addObserverForName:name object:nil
                         queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification *note) {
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
