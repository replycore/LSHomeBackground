# LSHomeBackground

LiveStore 首页背景图模块（dylib），注入宿主进程，在首页根视图最底层显示自定义背景图（只清全屏不透明的叶子背景层、HostingView 容器与根视图自身背景，其他内容容器不动）。

## 安装

1. 把 `LSHomeBackground.dylib` 放到 LiveStore 的 `Documents/Tweaks/`（文件 App › 我的 iPhone › LiveStore › Documents › Tweaks）。
2. LiveStore 设置 › 开发者设置，开启「向 LiveStore 自身加载模块」。
3. 重启 LiveStore 生效。

## 换图

- **应用内换图**：首页**三指长按**，先弹确认提示「是否更换背景图？」，点「更换」后弹出照片选择器，选中后保存到 `Documents/background.jpg` 并立即刷新背景。
- **手动放图**：把图片放到 `Documents/background.jpg`（也支持 `background.jpeg` / `background.png`），重启 LiveStore 生效。
- 无图时不显示背景。
- 诊断日志写在 `Documents/LSHomeBackground.log`（每次 apply 深度 12 的视图层级，及清了哪层背景），背景不显示或 UI 异常时把这个文件发回定案。

## 深色遮罩

浅色背景图会自动加黑色遮罩（平均亮度 >0.55 时 alpha 按亮度 0.25~0.5），白色应用名保持可读；深色图不加。想强制遮罩可在 `Documents/` 放一个空文件 `background.dim`（至少 0.3），删掉该文件重启即取消强制。

## 说明

- 只在宿主进程（bundle id `com.livestore.app` 前缀）生效，客人应用内不动作。
- 背景图 aspectFill 铺满，不挡触摸；启动后只 apply 一次，选图后立即刷新。
- 关闭模块：关掉「向 LiveStore 自身加载模块」或移走 dylib，重启即可。

- 不切换界面样式（切换会触发 SwiftUI 重绘闪白）；浅图靠自动遮罩保证名字可读。
- 弹窗关闭后自动补清背景，不会变回原样。
- 划后台再回来立即补清背景（零延迟，不黑屏）；冷启动窗口就绪立即生效。

v12：源头拦截 setBackgroundColor，SwiftUI 激活重绘恢复全屏不透明背景时强制 clear，根治切多任务/通知栏/回桌面闪烁；补清保留兜底。
v11：回前台/返回首页零延迟同步补清并确保图层，修回前台黑屏约 1 秒。
v10：移除界面样式切换与 window pattern 掩盖，浅图自动遮罩根治白闪。
