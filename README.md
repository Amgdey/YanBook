# 砚书（YanBook）

一款基于 **SwiftUI + UIKit (TextKit 1)** 构建的原生 iOS 多源小说 / 漫画与本地电子书阅读器，**零第三方依赖**，轻量省电、流畅跟手。

---

## 应用截图

| 书架 | 正文阅读 | 阅读统计 | 全网搜索 | 设置 |
| :---: | :---: | :---: | :---: | :---: |
| <img src="docs/screenshots/01-bookshelf.png" width="180" /> | <img src="docs/screenshots/02-reader.png" width="180" /> | <img src="docs/screenshots/03-stats.png" width="180" /> | <img src="docs/screenshots/04-search.png" width="180" /> | <img src="docs/screenshots/05-settings.png" width="180" /> |

---

## 核心特性

- **原生精致排版**：基于 TextKit 1 精确分页，支持仿真翻页、平移（点击无动画 / 拖动平移）与上下滚动，支持章节首尾滑动切章、左边缘右滑返回、自定义字体导入、段首缩进、下划线样式与一键排版预设。
- **多源阅读与漫画支持**：兼容 Legado 3.0（`.json`）与香色闺阁（`.xbs`，原生 XXTEA 解密）书源导入、导出与批量连通性/功能性体检；自动识别小说与漫画书源（内置漫画瀑布流阅读器）。
- **正文净化与离线缓存**：长按正文段落一键创建单书非破坏性净化/替换规则；支持缓存后 50 章 / 100 章 / 全部章节及单独清理缓存。
- **本地电子书支持**：原生零依赖解析导入 `.epub`（自动提取封面、目录与章节正文）与 `.txt`（自动识别 UTF-8 / UTF-16 / GB18030 / Big5 并智能分章），支持系统「共享 → 用砚书打开」。
- **阅读统计与封面刮削**：零定时器统计每日/累计阅读时长、连续阅读天数与单书排行；内置豆瓣 + 微信读书双源高清封面刮削，本地封面采用沙盒无关相对引用，重签更新不丢失。
- **手动云同步与全量备份**：支持坚果云 WebDAV（书籍上传/下载 + `bookProgress` 章节进度同步）与 KOReader 云同步（KOSync），纯手动按需触发、无后台轮询；设置内支持一键导出/恢复全部配置备份（`.json`）。

---

## 安装方式（新手推荐 Sideloadly 自签名）

前往 [Releases 页面](https://github.com/Amgdey/YanBook/releases) 下载最新未签名安装包 `YanBook-unsigned.ipa`。

如果你**从未接触过 iOS 自签名**，请直接阅读我们准备的零基础 PDF 教程（优先推荐 **Sideloadly**，支持 macOS 与 Windows，约 5 分钟完成安装并可开启 Wi-Fi 自动续签）：

- 📘 **[下载 / 查看《砚书 Sideloadly 新手自签名安装教程.pdf》](docs/YanBook-Sideloadly安装教程.pdf)**

---

## 本地编译

- 环境要求：macOS + Xcode（项目零第三方 SPM 依赖，本地内置 `Packages/BookSourceEngine` Swift Package）。
- 打开 `InkSourceReader.xcodeproj`，选择 `InkSourceReader` Scheme 即可直接运行或打包。

---

## 免责声明

本项目为纯本地阅读工具与开源学习项目，不内置任何侵权内容或商业书源；所有在线书源及本地文件均由用户自行导入与管理，请尊重版权，支持正版阅读。
