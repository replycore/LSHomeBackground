# LSHomeBackground

LiveStore 首页背景图模块（dylib），注入宿主进程，在首页根视图最底层显示自定义背景图（只把根视图及其直接子视图的全屏不透明纯色背景置为透明让图透出，不动更深层视图）。

## 安装

1. 把 `LSHomeBackground.dylib` 放到 LiveStore 的 `Documents/Tweaks/`（文件 App › 我的 iPhone › LiveStore › Documents › Tweaks）。
2. LiveStore 设置 › 开发者设置，开启「向 LiveStore 自身加载模块」。
3. 重启 LiveStore 生效。

## 换图

- **应用内换图**：首页**三指长按**，先弹确认提示「是否更换背景图？」，点「更换」后弹出照片选择器，选中后保存到 `Documents/background.jpg` 并立即刷新背景。
- **手动放图**：把图片放到 `Documents/background.jpg`（也支持 `background.jpeg` / `background.png`），重启 LiveStore 生效。
- 无图时不显示背景；已置透明的容器背景色重启 LiveStore 后恢复。

## 可选深色遮罩

在 `Documents/` 放一个空文件 `background.dim`，背景上加一层 0.3 黑色遮罩（图标文字更清晰）；删掉该文件重启即取消。

## 说明

- 只在宿主进程（bundle id `com.livestore.app` 前缀）生效，客人应用内不动作。
- 背景图 aspectFill 铺满，不挡触摸；切页回来自动保持，不重复添加。
- 关闭模块：关掉「向 LiveStore 自身加载模块」或移走 dylib，重启即可。
