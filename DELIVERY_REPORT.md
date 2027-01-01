# FileShelf MVP 真机实测与交付报告

> **交付日期**：2027-01-01  
> **安装路径**：`/Applications/FileShelf.app`  
> **源码目录**：`/Users/FHAZ/Workspace/FileShelf`  
> **实测硬件与系统**：一加平板 2 Pro（Snapdragon 8 Elite, `arm64`），macOS 27.3.1 (`26C91`)，16 GB RAM，Xcode 27.3 / Swift 6.4.4  

---

## 1. 核心性能与体量实测（对比目标约束）

| 指标 | 原定约束目标 | 实测结果 | 结论 |
| :--- | :--- | :--- | :--- |
| **`.app` 包体体积** | `< 3 MB` | **`384 KB`**（二进制 `373 KB`，对比 Dropover `55 MB` 缩小 146 倍） | **PASS** |
| **闲置后台 CPU** | `< 0.5%` | **`0.0%`**（零轮询 Timer） | **PASS** |
| **实际物理内存 (`phys_footprint`)** | `< 30 MB` | **`17 MB`**（峰值 `17 MB`；`ps` RSS 含系统共享框架约 `38.8 MB`） | **PASS** |
| **隐私权限弹窗** | 0 辅助功能 / 0 输入监控 | **0 权限、0 剪贴板访问弹窗** | **PASS** |
| **重复启动单实例保护** | 不多开进程并唤出现有实例 | `open -n /Applications/FileShelf.app` 实测仅保留单 PID 并唤出浮窗 | **PASS** |

---

## 2. Phase 1–4 真机验收矩阵明细

### Phase 1：全屏 Spaces 非激活浮窗 PoC
| 验收项 | 结果 | 实测现象与说明 |
| :--- | :--- | :--- |
| 全屏 Space 按 `⌥⇧Space` 光标处秒弹、不切出全屏、不抢焦点、不漏空格 | **PASS** | Carbon `RegisterEventHotKey` 0 权限正常消费热键，`.nonactivatingPanel` + `LSUIElement=true` 表现稳定 |
| 三指手势切换 Space 跟随显示 | **PASS** | 符合 macOS WindowServer 原生机制：滑动过渡动画期间暂隐，落定目标 Space 后自动恢复显示 |
| HUD 毛玻璃渲染与拖动跟手性 | **PASS** | Snapdragon 8 Elite 驱动下渲染正常，且内置「纯色半透明材质」兜底开关 |

### Phase 2：AppKit 拖入与批量拖出兼容 PoC
| 验收项 | 结果 | 实测现象与说明 |
| :--- | :--- | :--- |
| 1. Finder 跨 Space 多文件批量拖出（防误移原文件） | **PASS** | 3 层堆叠卡片预览 + 数量角标正常；`.outsideApplication` 强制 `.copy`，原文件保留在原位 |
| 2. 暂存架 → 微信 macOS（单文件 / 多文件 / 缓存网页图片） | **PASS** | 初版因拖出瞬间同步删缓存触发「文件不存在」，改为 UI 立即移除 + 磁盘缓存延迟 30 秒删除后恢复正常 |
| 3. 暂存架 → Chrome `<input type="file">` / 上传区 | **PASS** | 统一标准化 `NSURL`（无 `file:///.file/id=...`），正常识别上传 |
| 4. Chrome 网页图片暂存与自动清理 | **PASS** | 缓存统一存于 `NSTemporaryDirectory()/FileShelfCache`，移除/清空/退出自动清理 |
| 5. 原文件被删除后的失效灰显保护 | **PASS** | 优雅灰显并提示「原文件已移动或删除」，禁止拖出、无崩溃 |
| 6. 纯文本拖出（标准输入框 + Finder `.txt`） | **PASS** | 修复了 Swift 子类 `NSFilePromiseProvider` 的 `init()` 崩溃与 Electron/微信误判文件承诺问题：默认拖出纯 `NSString`（微信/Chrome/备忘录等标准输入框直接粘贴文字，Finder 生成 `.textClipping`）；按住 `⌥` 拖到 Finder 走 `PlainTextPromiseProvider` 生成 `Snippet-xxxx.txt`（注：Antigravity 聊天框自身仅接管文件附件落点，不接收跨应用纯文本拖拽） |
| 7. 从剪贴板一键入架 | **PASS** | 复用同一套拖入解析管线，支持文件、截图/图片、网页 URL 与纯文本 |

### Phase 3：144Hz 晃动唤出、屏边触发与偏好设置
| 验收项 | 结果 | 实测现象与说明 |
| :--- | :--- | :--- |
| 1. 正常框选文字、拖窗口标题栏、滚动页面 | **PASS** | 基于 `NSPasteboard(name: .drag).changeCount` 判定，0 误触、0 剪贴板弹窗 |
| 2. 鼠标 / 触控板拖拽晃动唤出 | **PASS** | 144Hz 分段位移累积 + 方向向量反转算法稳定触发；支持在偏好设置中实时调节灵敏度档位与参数 |
| 3. 拖拽贴近左右屏边中段唤出 | **PASS** | 避开上下触发角（中段 70%），边缘宽度与停留时长可在偏好设置实时调节 |
| 4. 原生偏好设置窗口与持久化 | **PASS** | 支持灵敏度档位（高/中/低/自定义）、滑块微调、自动收起延迟、材质切换，`UserDefaults` 持久化 |
| 5. 纯触屏单步唤出与拖拽防消失 | **PASS** | 修复为左键/触屏轻点菜单栏图标 1 步直弹架子、右键出菜单、架子自带齿轮设置入口，并移除点击外部误关空架子的逻辑（改由可调 8 秒自动收起控制） |

---

## 3. macOS 27.3.1（一加平板 2 Pro）系统级实测记录与调优

1. **`ErhaiTouchScreenHID` 原生直触机制**：一加平板 2 Pro 的触屏驱动走 macOS 原生 `IOHIDEventTypeDigitizer`（`Usage Page 0x0D / Usage 0x04`），手指直触不移动系统光标 `NSEvent.mouseLocation`，也不向后台 App 广播全局 `NSEvent`。因此 MVP 阶段采用「鼠标/触控板全局晃动 + 触屏 1 步轻点菜单栏图标唤出」的零权限方案。
2. **微信/异步接收方读临时文件竞态**：`draggingSession(_:endedAt:operation:)` 返回 `.copy` 时，微信等目标 App 往往尚未完成异步读取/上传；对缓存文件采用「UI 即时移除 + 磁盘延迟 30 秒清理（手动清空/退出时立即清理）」彻底解决。
3. **Swift 6.4 子类化 `NSFilePromiseProvider`**：AppKit 的 `init(fileType:delegate:)` 内部回调用 `init()`，Swift 子类必须显式实现 `override init()`，否则会在 `SIGTRAP` 崩溃。
4. **纯文本同时兼容输入框与 Finder**：带 `NSFilePromise` 元数据的拖拽会被微信/Electron 视为文件附件；拆分「默认纯 `NSString`」与「`⌥` + 拖拽生成 `.txt`」是 macOS 上兼容性最稳的方案。

---

## 4. 下一步 V2 建议（按性价比排序）

1. **空格 Quick Look 预览（`QLPreviewPanel`）**：选中卡片按空格即时预览文档/图片/PDF，零外部依赖。
2. **本地右键快捷动作**：一键打包 `.zip`、AirDrop（`NSSharingService`）、复制文件路径、原生 `ImageIO` 图片转格式/压缩。
3. **多架子并行 + 锁定置顶（Pin）**：支持同时开多个独立暂存架分批整理不同任务的文件。
4. **登录自启（`SMAppService.mainApp`）+ 自定义全局快捷键录制器**。
5. **可选触屏全局晃动模块（需输入监控权限）**：如需纯手指全局晃动唤出，可作为独立开关，在钥匙串建立自签名证书 `LocalShelfDev` 后通过 `IOHIDManager` 读取 `ErhaiTouchScreenHID` 原始触点轨迹。
