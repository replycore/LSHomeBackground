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

## 可选深色遮罩

在 `Documents/` 放一个空文件 `background.dim`，背景上加一层 0.3 黑色遮罩（图标文字更清晰）；删掉该文件重启即取消。

## 说明

- 只在宿主进程（bundle id `com.livestore.app` 前缀）生效，客人应用内不动作。
- 背景图 aspectFill 铺满，不挡触摸；启动后只 apply 一次，选图后立即刷新。
- 关闭模块：关掉「向 LiveStore 自身加载模块」或移走 dylib，重启即可。

- 应用名自动反色：按背景图平均亮度切换浅/深界面样式。
- 弹窗关闭后自动补清背景，不会变回原样。
- 划后台再回来自动补清背景；冷启动窗口就绪立即生效，不闪原背景。

v9：window 背景设为背景图 pattern，弹窗/冷启动间隙不闪白；hook makeKeyAndVisible 显示前同步设背景。
