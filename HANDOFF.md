# 砚书（YanBook）项目交接文档（HANDOFF）

> 本文档用于在开启新对话时实现**无损上下文交接**。新会话启动后，只需先阅读本文件即可完整掌握项目架构、环境配置、用户偏好与最新状态。

---

## 1. 当前目标与背景

- **项目名称**：**砚书（YanBook）** — 类似「香色闺阁」与「阅读（Legado）」的 iOS 原生多书源阅读 App。
- **核心定位**：
  - 兼容 **Legado 3.0 JSON** 与 **香色闺阁（`.xbs` / JSON）** 书源导入与解析。
  - 同时支持 **本地 TXT 书籍导入**（UTF-8 / UTF-16 / GBK / GB18030 自动识别 + 智能中文章节切分），满足独立本地阅读及 App Store 合规要求。
  - 原生 **SwiftUI（`@Observable`）+ UIKit / TextKit 混编**架构，零第三方 SPM 依赖。

---

## 2. 环境与工程信息（重要）

- **工程根目录**：`/Users/amgdey/.gemini/antigravity/scratch/InkSourceReader`
- **Xcode 工程**：`/Users/amgdey/.gemini/antigravity/scratch/InkSourceReader/InkSourceReader.xcodeproj`
  - 使用现代 `PBXFileSystemSynchronizedRootGroup`，放在 `InkSourceReader/` 目录下的 Swift / 资源文件会被自动纳入构建，无需手动改 `.pbxproj` 文件列表。
- **App 基础配置**：
  - 显示名：`砚书`（`CFBundleDisplayName`）
  - Bundle ID：`com.yanbook.reader`
  - Deployment Target：`iOS 26.0`（使用本机 Xcode 27.2 / `iPhoneOS27.2.sdk` / `iPhoneSimulator27.2.sdk`）
  - 已配置 1024×1024 无透明通道图标（`Assets.xcassets/AppIcon.appiconset`）和苹果强制隐私清单（`Resources/PrivacyInfo.xcprivacy`）
- **命令行工具链注意事项**：
  - 系统默认 `xcode-select` 指向 CommandLineTools，命令行执行 `xcodebuild` / `swift test` 时**必须加前缀**：
    ```bash
    DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
    ```
- **常用构建与测试命令**：
  - 运行书源引擎单元测试（当前 `7/7` 全部通过）：
    ```bash
    cd /Users/amgdey/.gemini/antigravity/scratch/InkSourceReader/Packages/BookSourceEngine && \
    DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
    ```
  - 模拟器编译验证：
    ```bash
    cd /Users/amgdey/.gemini/antigravity/scratch/InkSourceReader && \
    DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild \
      -project InkSourceReader.xcodeproj -scheme InkSourceReader \
      -destination 'generic/platform=iOS Simulator' -configuration Debug build CODE_SIGNING_ALLOWED=NO
    ```
  - 导出未签名真机 `arm64` `.ipa` 到桌面（**仅在用户明确要求时执行**）：
    ```bash
    cd /Users/amgdey/.gemini/antigravity/scratch/InkSourceReader && \
    DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild \
      -project InkSourceReader.xcodeproj -scheme InkSourceReader \
      -destination 'generic/platform=iOS' -configuration Release \
      -derivedDataPath ./build/DerivedData build \
      CODE_SIGN_IDENTITY="" CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO && \
    rm -rf ./build/Payload ./build/YanBook-unsigned.ipa /Users/amgdey/Desktop/YanBook-unsigned.ipa && \
    mkdir -p ./build/Payload && \
    cp -R ./build/DerivedData/Build/Products/Release-iphoneos/InkSourceReader.app ./build/Payload/ && \
    (cd ./build && zip -qry YanBook-unsigned.ipa Payload) && \
    cp ./build/YanBook-unsigned.ipa /Users/amgdey/Desktop/YanBook-unsigned.ipa && \
    rm -rf ./build/Payload
    ```
- **最新桌面包**：`/Users/amgdey/Desktop/YanBook-unsigned.ipa`（约 **3.3 MB**，真机 `arm64` Release 未签名包；用户目前无付费 Apple Developer 账号，通过侧载工具安装）。

---

## 3. 核心目录与关键文件清单

### A. 书源解析引擎（`Packages/BookSourceEngine`）
- `Sources/BookSourceEngine/Models/BookSource.swift`：Legado 3.0 完整书源模型（容错解码 Int/Bool/String）。
- `Sources/BookSourceEngine/Models/BookModels.swift`：`SearchBookResult`（含 `sourceType`）、`BookDetail`、`ChapterInfo`、`ChapterContent`、`SourceImportReport`、`SourceDebugLog`。
- `Sources/BookSourceEngine/Parser/HTMLParser.swift`：容错 HTML DOM 解析与实体解码。
- `Sources/BookSourceEngine/Parser/CSSSelector.swift`：CSS 选择器引擎。
- `Sources/BookSourceEngine/Parser/XPathEvaluator.swift`：XPath 解析器。
- `Sources/BookSourceEngine/Parser/JSONPathEvaluator.swift`：JSONPath 解析器。
- `Sources/BookSourceEngine/Parser/TextSanitizer.swift`：清洗简介与正文中的字面 `\n`/`\r`/`\t`、`<br/>`/畸形 `br/`、残留 HTML 标签及实体。
- `Sources/BookSourceEngine/Engine/RuleAnalyzer.swift`：Legado 链式 `@` 规则、简写 `a.0`、`!0:5` 切片、`||`/`&&`、`##正则##替换`、`JavaScriptCore`（已配 `exceptionHandler`）。
- `Sources/BookSourceEngine/Converter/SourceImporter.swift`：自动识别 Legado JSON、香色闺阁 JSON（含 URL 键值字典）与 zlib/gzip/plist/二进制包装的 `.xbs`，并自动映射小说/漫画 `bookSourceType`。
- `Sources/BookSourceEngine/Network/SourceHTTPClient.swift`：支持 `url, {options}`（容忍空格换行）、POST JSON 不误编码中文、`@js:` 动态 `searchUrl`、自动 `Referer`、UTF-8/GBK/GB18030/Big5、搜索独立 `6.5s` 快速超时。
- `Sources/BookSourceEngine/Engine/BookSourceService.swift`：搜索（含精确搜索 302 直跳详情页兜底）、详情、目录（`normalizeChapterOrder` 智能去重 + 剥离顶部「最新章节」倒序块 + 全倒序纠偏）、正文（含翻页拼接）、实时调试器。
- `Tests/BookSourceEngineTests/BookSourceEngineTests.swift`：7 个单元测试覆盖全部核心路径。

### B. iOS App 主工程（`InkSourceReader/`）
- `App/InkSourceReaderApp.swift`：入口、标准 4 Tab 布局（书架 / 书源 / 设置 / 搜索，不使用会弹跳的 `role: .search`）、首次启动强制弹出《用户协议与免责声明》、`.onOpenURL` 导入书源或 `.txt`。
- `Models/BookshelfBook.swift`：书架书籍与 `BookBookmark` 书签模型（容错解码）。
- `Models/ReaderSettings.swift`：`AppAppearanceMode`（跟随系统/浅色/深色）、6 套 `ReaderTheme`（含 OLED `#000000` **纯黑护眼**）、4 种 `PageTurnMode`（仿真/平移/无动画/滚动）、`ReaderTypographyPreset`（**微信读书 / 番茄小说 / 经典纸书**）、内置中文字体 + 自定义字体名、下划线样式/偏移、四边独立边距、字间距、页眉页脚开关。
- `Models/AppFont.swift`：软件 UI 字体定义（已按用户要求恢复为 iOS 系统默认字体）。
- `Store/AppStore.swift`：`@Observable` 全局状态管理、进度 2.5s 防抖写盘、设置 0.8s 防抖写盘、书源响应耗时记录、书签增删查、豆瓣书封防重复后台串行刮削、异步本地 TXT/书源导入、批量启用禁用删除书源。
- `Store/StorageManager.swift`：后台串行 `ioQueue` 紧凑 JSON 落盘、章节缓存与本地封面目录管理。
- `Store/DoubanCoverScraper.swift`：豆瓣 `subject_suggest` + 移动端 Rexxar 兜底刮削高清封面，带 `Referer: https://book.douban.com/` 直接下载到本地缓存。
- `Store/CustomFontManager.swift`：按需导入 `.ttf`/`.otf`/`.ttc` 并通过 `CoreText` 动态注册。
- `Store/LocalBookImporter.swift`：本地 `.txt` 编码识别与智能中文章节切分。
- `Views/Bookshelf/BookshelfView.swift` & `BookCoverView.swift`：网格/列表切换、`+` 导入本地 TXT、长按「切换书源」（`SwitchBookSourceSheet` 并发快源搜源 + 停止/取消切换）、封面 `NSCache` 异步缩略图缓存（已修复 `abs(Int.min)` 崩溃）。
- `Views/Search/SearchView.swift`：`.safeAreaInset` 顶部常驻固定高度搜索栏、10 路按 `respondTime` 优先并发搜索、类型过滤（全部/文本小说/图片漫画）、三档匹配（精准匹配/关键字匹配/全部结果）、归一化同名合并 + **多作者独立标注**、分源诊断（含耗时）、圆角卡片式「搜索说明」。
- `Views/Detail/BookDetailView.swift`：书籍详情、目录预览与 **「取消加载」** 键、换源标注作者、`ChapterListPickerView`（目录 + 书签双标签切换）。
- `Views/Sources/BookSourceListView.swift` / `BookSourceEditorView.swift` / `BookSourceDebugView.swift`：`.safeAreaInset` 常驻搜索框 + 分组条、**批量管理模式**（多选/全选/批量启用/禁用/删除）、表单/JSON 双模式编辑、逐步调试控制台。
- `Views/Reader/ReaderView.swift` & `PagedReaderContainer.swift` & `TextKitPaginator.swift`：
  - TextKit 精准分页（防 `NaN` 与最大 500 页死循环防护）、`ReaderTextView` 自定义行下划线绘制（实线/虚线/点线/双线 + `0~8pt` 垂直偏移）、上下左右四边独立边距。
  - 修复 `UIPageViewController` `.pageCurl` 连点闪退（`isTransitioning` 锁）与 `.scroll` 往上一页翻的上下跳动（`contentInsetAdjustmentBehavior = .never` + 显式 `topSafeInset` 锚定）。
  - 精致主题自适应上下 HUD、一键书签 + Toast、滑块拖动预览+松手直达、章节加载 **「取消加载」** 键、页眉页脚显示开关（章节名/时间/电量/页数）、按需启停电池监控与系统休眠。
- `Views/Settings/SettingsView.swift` & `LegalAgreementView.swift`：App 全局深色模式、字体管理与导入、清理缓存、用户协议与免责声明（已删除「书源兼容说明」）。

---

## 4. 已确认的用户偏好与约束（请务必保持，勿回退）

1. **软件字体**：App 界面使用 **iOS 系统默认字体**；正文默认使用系统自带 **华文宋体**，大型字体（如 32MB `京華老宋体.ttf`）改为**按需导入**，不打入包体以保持 3MB 左右轻量体积。
2. **设置页**：不要加回「书源兼容说明」；保持首次启动弹出《用户协议与免责声明》。
3. **搜索栏**：搜索页与书源页均使用 `.safeAreaInset(edge: .top)` 常驻搜索栏，避免系统 `.searchable` 折叠隐藏或挤压下方内容；底部保持标准 4 Tab。
4. **豆瓣刮削**：静默自动触发（加入书架时 + 首次冷启动补全，失败不再重复冷启动请求），不添加额外手动按钮。
5. **IPA 生成**：修改代码后默认只做模拟器编译/单元测试验证，**仅在用户明确说「生成 ipa」时才打包导出到 `/Users/amgdey/Desktop/YanBook-unsigned.ipa`**。

---

## 5. 潜在后续扩展方向（尚未实现，按用户需求推进）

- [ ] 图片漫画阅读器（目前搜索已支持按「图片漫画」类型过滤，但正文渲染器当前仅针对文本排版，尚未针对漫画图片列表做瀑布流/缩放阅读器）。
- [ ] 本地 EPUB 导入解析。
- [ ] 净化替换规则（自定义正则过滤正文广告语）与发现页（`exploreUrl` 分类榜单）。
- [ ] TTS 语音听书 / WebDAV 书架与进度同步。
- [ ] 如需兼容 iOS 17/18 老设备真机，可将 `IPHONEOS_DEPLOYMENT_TARGET` 从 `26.0` 下调至 `17.0` 或 `18.0`。
