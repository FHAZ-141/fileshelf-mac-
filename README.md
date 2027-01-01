# FileShelf

极简、原生、零第三方依赖的 macOS 悬浮文件暂存架（类 Dropover / Yoink），纯 **SwiftPM + AppKit + SwiftUI** 打造。

- **极致轻量化**：`.app` 包体仅约 **630 KB**，常驻内存 **~16 MB**，闲置后台 CPU **0.0%**
- **纯本地引用**：拖入本地文件/文件夹仅存路径引用，绝不拷贝原文件；网页图片与截屏缓存至系统临时目录，移除或退出自动清理
- **全屏 Spaces 跨桌面跟随**：基于 `.nonactivatingPanel` + `LSUIElement`，全屏应用内唤出不切出桌面、不抢输入框焦点
- **按拖入批次智能堆叠**：一起拖入的多文件自动合并为堆叠组（一拖全走、可展开单删/单拖）；分开拖入的保持独立行
- **Dropover 风格右侧文件操作条**：
  - 原生 **Quick Look** 快速预览（点击眼睛图标或按空格）
  - 一键打包 **ZIP**（`ditto` / `zip`）
  - **AirDrop** 直接分享
  - 原生 `ImageIO` **图片转 JPEG / PNG / 缩放 50%**
  - 复制文件/路径、在访达中显示
- **类 Windows `⇧⌘S` 截屏入架**：按下 `⇧⌘S` 立刻进入上次记忆的截屏模式（区域 / 窗口 / 全屏 / 延时 3 秒），顶部悬浮模式条随时切换，截完自动入架并复制到剪贴板（基于 Apple `ScreenCaptureKit`）
- **0 权限鼠标/触控板唤出**：支持拖拽晃动光标、贴近左右屏边、自定义全局快捷键（Carbon `RegisterEventHotKey`），以及触屏 1 步轻点菜单栏图标在正下方弹出

## 默认快捷键（均可在偏好设置中自定义录制）

| 快捷键 | 功能 |
| :--- | :--- |
| `⇧⌘S` | 快捷截屏入架（类 Windows 顶部模式条） |
| `⌥⇧Space` | 显示 / 隐藏悬浮暂存架 |
| `⌥⇧A` | 从剪贴板一键入架 |

## 本地编译与安装

```bash
# 编译、安装到 /Applications 并自动启动
./scripts/bundle.sh --install

# 同时生成标准 macOS 安装镜像 build/FileShelf-<version>.dmg
./scripts/bundle.sh --install --dmg
```

> **持久签名提示（防重编译掉录屏权限）**：可在「钥匙串访问 → 证书助理 → 创建证书」中创建名为 `LocalShelfDev` 的自签名「代码签名」证书并设为始终信任，`scripts/bundle.sh` 会自动识别并使用它签名。

## 自动发布 Release

推送 `v*` 标签即可触发 `.github/workflows/release.yml` 自动构建 `.dmg` 并发布到 GitHub Releases，应用内「检查更新…」会自动检测最新版本并提供一键下载：

```bash
git tag v0.1.0
git push origin v0.1.0
```
