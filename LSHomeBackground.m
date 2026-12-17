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

/// 诊断：打印 rootView 及直接子视图的类名/尺寸/背景 alpha，
/// 用于判断哪一层全屏不透明背景盖住了背景图。
static void LSLogViewHierarchy(UIView *rootView) {
    NSLog(@"[LSHomeBackground] root=%@ size=%@ bgAlpha=%.2f subviews=%lu",
          NSStringFromClass(rootView.class),
          NSStringFromCGSize(rootView.bounds.size),
          LSBackgroundAlpha(rootView),
          (unsigned long)rootView.subviews.count);
    for (UIView *subview in rootView.subviews) {
        NSLog(@"[LSHomeBackground]   sub=%@ size=%@ bgAlpha=%.2f tag=%ld hidden=%d",
              NSStringFromClass(subview.class),
              NSStringFromCGSize(subview.bounds.size),
              LSBackgroundAlpha(subview),
              (long)subview.tag, subview.hidden);
    }
}

/// 只清 rootView 自身及其直接子视图（深度 1）中全屏尺寸、纯色不透明的
/// 背景，让 rootView 最底层的背景图透出。不递归深层：v2 深度 6 清背景
/// 后真机只剩图片、UI 全被挡，疑似清掉了 SwiftUI 内容渲染层。
static void LSClearShallowBackgrounds(UIView *rootView) {
    NSMutableArray<UIView *> *candidates = [NSMutableArray arrayWithObject:rootView];
    [candidates addObjectsFromArray:rootView.subviews];
    for (UIView *view in candidates) {
        if (view.tag == kLSBGImageTag || view.tag == kLSBGDimTag) continue;
        if (view.bounds.size.width < rootView.bounds.size.width * 0.95 ||
            view.bounds.size.height < rootView.bounds.size.height * 0.95) continue;
        CGFloat alpha = 0;
        if ([view.backgroundColor getRed:NULL green:NULL blue:NULL alpha:&alpha] && alpha > 0.99) {
            view.backgroundColor = UIColor.clearColor;
            view.opaque = NO;
            NSLog(@"[LSHomeBackground] 已清全屏纯色背景: %@", NSStringFromClass(view.class));
        }
    }
}

/// 背景图插回 rootView 最底层（不进 window 层、不 bringSubviewToFront），
/// 只清深度 1 的全屏不透明容器背景；无图则移除背景图层（已清的背景色
/// 不恢复，重启恢复）。幂等，可反复调用。
static void LSApplyBackground(void) {
    if (!LSIsHostProcess()) return;
    UIWindow *window = LSKeyWindow();
    UIView *rootView = window.rootViewController.view;
    NSString *path = LSBackgroundImagePath();
    NSLog(@"[LSHomeBackground] apply: path=%@ window=%@ root=%@",
          path, window ? @"found" : @"nil", rootView ? @"found" : @"nil");
    if (!window || !rootView) return;
    LSLogViewHierarchy(rootView);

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
        [imageView removeFromSuperview];
        [dimView removeFromSuperview];
        if (!path) NSLog(@"[LSHomeBackground] 未找到 Documents/background.jpg，不显示背景");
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

    LSClearShallowBackgrounds(rootView);
    NSLog(@"[LSHomeBackground] apply 完成: 背景已置于 rootView 最底层");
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
    [picker dismissViewControllerAnimated:YES completion:nil];
    PHPickerResult *result = results.firstObject;
    if (!result) return;
    [result.itemProvider loadObjectOfClass:UIImage.class completionHandler:^(id<NSItemProviderReading> object, NSError *error) {
        if (![object isKindOfClass:UIImage.class]) {
            NSLog(@"[LSHomeBackground] 读取所选图片失败: %@", error);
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
            NSLog(@"[LSHomeBackground] 保存背景图失败: %@", writeError);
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
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:@"是否更换背景图？"
                         message:nil
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消"
                                              style:UIAlertActionStyleCancel
                                            handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"更换"
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        PHPickerConfiguration *config = [[PHPickerConfiguration alloc] init];
        config.selectionLimit = 1;
        config.filter = [PHPickerFilter imagesFilter];
        PHPickerViewController *picker = [[PHPickerViewController alloc] initWithConfiguration:config];
        picker.delegate = [LSBackgroundPickerDelegate shared];
        [root presentViewController:picker animated:YES completion:nil];
    }]];
    [root presentViewController:alert animated:YES completion:nil];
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

static void (*orig_viewDidAppear)(id, SEL, BOOL);
static void hooked_viewDidAppear(id self, SEL _cmd, BOOL animated) {
    orig_viewDidAppear(self, _cmd, animated);
    if (LSIsHostProcess() && self == LSKeyWindow().rootViewController) {
        LSApplyBackground();
        LSInstallGesture();
    }
}

__attribute__((constructor))
static void LSHomeBackgroundInit(void) {
    if (!LSIsHostProcess()) return;
    Method method = class_getInstanceMethod(UIViewController.class, @selector(viewDidAppear:));
    orig_viewDidAppear = (void *)method_getImplementation(method);
    method_setImplementation(method, (IMP)hooked_viewDidAppear);

    [[NSNotificationCenter defaultCenter]
        addObserverForName:UIWindowDidBecomeKeyNotification object:nil
                     queue:NSOperationQueue.mainQueue
                usingBlock:^(NSNotification *note) {
                    LSApplyBackground();
                    LSInstallGesture();
                }];
    // 宿主启动早期窗口未就绪，延迟补一次
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
                       LSApplyBackground();
                       LSInstallGesture();
                   });
    NSLog(@"[LSHomeBackground] 已加载（宿主进程）");
}
