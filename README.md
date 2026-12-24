<p align="center">
  <img src="docs/images/icon.png" alt="结绳" width="128" />
</p>

<h1 align="center">结绳 Knot</h1>

<p align="center">Mac 菜单栏里的记事本：随手记几个关键词，AI 帮你补全成一条完整的记忆，存成 Markdown。</p>

<p align="center">
  <a href="https://github.com/deconrecon/knot-memo/actions/workflows/test.yml"><img alt="tests" src="https://github.com/deconrecon/knot-memo/actions/workflows/test.yml/badge.svg"></a>
  <img alt="platform" src="https://img.shields.io/badge/platform-macOS%2014%2B-lightgrey">
  <img alt="license" src="https://img.shields.io/badge/license-MIT-green">
</p>

<p align="center">简体中文 · <a href="README.en.md">English</a></p>

![记、反问、预览](docs/images/flow.png)

名字取自"结绳记事"：在绳子上打一个结，记下一件事。

按一下快捷键，面板从菜单栏弹出。随手写下"周三 牙医"这样的几个词，AI 会先问你缺的信息（几点？去哪家？），再整理成带标题、类目和标签的一条记忆，存进你指定的文件夹。每条记忆是一个独立的 Markdown 文件，用 Obsidian、任何编辑器，或者交给其他 AI Agent 都能直接读。

## 功能

- **记**：一行起步，随字往下长。`⌘↩` 交给 AI 整理，`⌘⇧↩` 不经 AI 直接保存原文。可以拖入或粘贴图片和文件。
- **反问**：信息不够时，AI 先问你几个问题（最多 3 轮，可设置），回车跳到下一题，也可以贴图片或文件当回答（AI 只看得到文件名）；`⌘↩` 不答了，就这样整理。
- **预览**：先给出文件名和类目，点标题或正文直接改，`⌘L` 换类目，`⌘T` 加标签，回车保存。
- **找**：`⌘F` 进入搜索，面板展宽成左列表、右正文；搜不到时回车就把这个词记成新记忆。`⌘E` 直接改标题和正文；右键可以在 Finder 中显示、手动归档（可撤销）或移到废纸篓。正文里的表格照常显示，列太多时可以左右滚动。文件名就是标题，重名时加 (2)。
- **补充**：在"找"里点预览末尾的"＋ 补充"或右键"补充…"，写下补充或更正，图片和文件可以拖入或粘贴；由 AI 整合进原记忆并留给你检查确认，也可以不经 AI 直接追加。
- **历史版本**：记忆被 AI 修改、在"找"里编辑或补充之前，会自动留一份旧版（每条最多 30 份，放在 `.knot/history/`）；在"找"里点预览标题下面的"… 改过"看改了什么，`⌘↩` 恢复。勾待办和改级别不留。
- **待办**：正文里的 `- [ ]` 就是待办，不用单独的类目。"找"里的"☐ 待办"把各类目没勾完的记忆汇总在一起，按截止日期（`📅 2026-12-23`）排序；在预览里点方框就能勾掉，写法和 Obsidian Tasks 插件一致。
- **分级**：每条记忆分为 ★ 重要、普通、⏳ 临时三级，AI 整理时给出建议，确认前或在"找"里右键都能改。重要的在搜索和 INDEX.md 里排在前面，"找"里有"★ 重要"筛选；临时的到期（默认 30 天，编辑会顺延）后移到库里的 `.knot/archive/`，不删除，面板上可一键撤销。有未完成待办或被其他记忆引用的不会归档。
- **置顶**：面板默认点别处就收起；点底栏右下角的图钉可以让它一直留在屏幕上。
- **改大小**：拖面板的边或角就能改，"记"和"找"各记各的大小；"记"拖到最矮，就恢复成随文字变高。
- **后台整理**：整理时按 `esc` 收起面板，后台继续。整理完菜单栏图标多一个小点，等你回来确认。
- **三套外观**：素笺、绳尺、澄明，各有浅色和深色，设置窗口一起跟着变。
- **给 Agent 用**：记忆库根目录自动维护 `INDEX.md`（索引）和 `AGENTS.md`（说明）；自带 `knot-mcp`，Claude Code 等工具可以通过 MCP 搜索、读取、新增和修改记忆。
- **模型自选**：任何 OpenAI 兼容接口都行，比如本机的 Ollama、LM Studio、oMLX，也可以用云端服务。支持设置思考档位。

![找](docs/images/find.png)

![历史版本和补充](docs/images/history.png)

![三套外观，各有浅色和深色](docs/images/themes.png)

## 安装

**下载安装包**：在 [Releases](https://github.com/deconrecon/knot-memo/releases/latest) 下载 `Knot-x.x.x-arm64.dmg`（Apple 芯片 Mac，macOS 14 及以上），打开后把"结绳"拖进"应用程序"。已经装了的，在"设置 → 通用"最下面看版本号。

安装包没有 Apple 开发者签名，也没有经过公证，第一次打开会被系统拦下：

1. 看到"Apple 无法验证……"时，先点"完成"（不要点"移到废纸篓"）。
2. 打开"系统设置 → 隐私与安全性"，在页面下方找到"结绳"，点"仍要打开"，按提示确认。

如果提示"已损坏，无法打开"，先确认安装包是从上面的 Releases 下载的，再在终端运行：

```bash
xattr -dr com.apple.quarantine /Applications/Knot.app
```

**或者从源码打包**，需要 Xcode 或 Command Line Tools（Swift 6 工具链）：

```bash
git clone https://github.com/deconrecon/knot-memo.git
cd knot-memo
bash scripts/build-app.sh      # 打包成 build/Knot.app
open build/Knot.app
```

## 第一次使用

结绳只在菜单栏显示，没有 Dock 图标。第一次启动会自动打开设置：

1. **记忆库**：选一个文件夹存放记忆，可以放在 Obsidian 库里面。
2. **AI**：填接口地址，例如本机 Ollama 的 `http://127.0.0.1:11434/v1`；需要密钥就填上（密钥存在 macOS 钥匙串里）。点 ↻ 获取模型列表，再点"测试连接"。
3. 按 `⌃⌥K` 打开面板，开始记。快捷键可以在"通用"里换。

如果记忆库放在"文稿"或"桌面"里，第一次读写时 macOS 会询问文件夹访问权限，点"允许"。

![设置](docs/images/settings.png)

## 快捷键

| 场景 | 按键 | 作用 |
|---|---|---|
| 任何地方 | `⌃⌥K` | 打开或收起面板（可在设置里换成 `⌃Space`、`⌥Space`、`⌘⇧K`） |
| 任何地方 | `⌃⇧Space` | 语音听写（需在设置里打开"语音输入"） |
| 记 | `⌘↩` / `⌘⇧↩` | AI 整理 / 直接保存原文 |
| 记 | `⌘F` 或 `⌘2` | 进入"找" |
| 反问 | `↩` / `⌘↩` / `⌘K` | 下一题 / 就这样整理 / 跳过反问 |
| 预览 | `↩` / `⌘L` / `⌘T` | 保存 / 换类目 / 加标签 |
| 找 | `↑↓` / `↩` | 选择 / 用默认应用打开 |
| 找 | `⌘C` / `⌘⇧C` | 复制正文（拖选了文字时只复制选中的）/ 复制文件路径 |
| 找 | `⌘E` | 编辑选中的记忆 |
| 编辑 | `⌘S` / `esc` | 保存 / 取消（有改动时连按两次 `esc` 放弃） |
| 补充 | `⌘↩` / `⌘⇧↩` | 交给 AI 整合 / 直接追加 |
| 历史版本 | `⌘↩` / `esc` | 恢复这一版 / 返回 |
| 找 | `⌘N` | 回到"记" |
| 面板 | `esc` | 收起（整理中会在后台继续）；按住不放丢弃草稿 |

## 记忆的样子

每条记忆一个文件，放在 `<记忆库>/<类目>/标题.md`，图片等附件放在 `<记忆库>/assets/年-月/`：

```markdown
---
id: knot-20261215-140313-b1d2
title: 2026-12-23 洗牙
category: 生活
tags: [牙医, 洗牙, 日程]
summary: 2026-12-23（下周三）下午三点在市中心诊所洗牙。
created: 2026-12-15T14:03:13+08:00
updated: 2026-12-15T14:03:13+08:00
status: organized
model: local-model
source: knot
---

- **时间**：2026-12-23（下周三）下午三点
- **事项**：洗牙
- **地点**：市中心诊所

## 原始记录

> 周三 牙医

- 问：周三具体是几点？
  答：下周三下午三点，市中心诊所
```

类目默认有工作、研发、踩坑、想法、资料、生活和收件箱，可以在设置里增删、改说明（最多 15 个）。AI 按类目说明归类，分不出来的放进收件箱。

## 接入其他 Agent（MCP）

`Knot.app` 里带了一个 MCP 服务器 `knot-mcp`，提供五个工具：`remember`（新增记忆）、`update_memory`（修改已有记忆）、`search_memories`、`read_memory`、`list_categories`。它默认读取结绳设置里的记忆库位置，也可以用 `--root <路径>` 参数或 `KNOT_ROOT` 环境变量指定。

`update_memory` 只在你要求时使用：它可以替换几句话、在末尾追加、勾待办、改标题和标签。你的原话（"原始记录"）改不了，每次修改前都会留旧版。

以 Claude Code 为例：

```bash
claude mcp add knot -- /Applications/Knot.app/Contents/MacOS/knot-mcp
```

也可以不敲命令：在设置的"高级"页点"复制"，把这段接入说明发给 Claude Code、Codex 等 Agent，它会帮你接好。

## 隐私

- 记忆只存在你选的文件夹里，结绳不上传任何内容。
- 只有点"AI 整理"时，原话才会发给你在设置里填的模型接口。想完全不出本机，就用本机模型。
- 接口密钥存在 macOS 钥匙串里，不写进设置文件或记忆库。

## 开发

```bash
bash scripts/test.sh                        # 跑测试
bash scripts/build-app.sh                   # 打包 build/Knot.app
KNOT_DEBUG_GALLERY_DIR=/tmp/knot-gallery \
  build/Knot.app/Contents/MacOS/Knot        # 离屏渲染所有状态和主题的截图，不碰真实记忆库
```

每次重新打包后，macOS 会把它当成新应用，重新询问文件夹权限。在本机建一个自签名证书就能固定签名，以后不再重复询问（只在本机有效，不能用来分发）：

```bash
bash scripts/create-local-signing-identity.sh
```

建好后 `build-app.sh` 会自动用它签名。第一次签名时，系统会问是否允许 codesign 使用这个密钥，点"始终允许"。

主要代码：

```
KnotCore/        记忆的读写、索引、搜索、模型客户端、提示词（不依赖界面）
KnotMCPCore/     MCP 工具实现
KnotMCP/         knot-mcp 可执行文件
Flytrap/KnotUI/  面板、设置窗口、主题
Flytrap/         上游 Flytrap 的应用外壳（菜单栏、快捷键、听写），改动处标有 KNOT-HOOK
packaging/       Info.plist、图标
```

## 来源与致谢

结绳基于 [Flytrap](https://github.com/jakobtfaber/flytrap)（作者 Jakob Faber，MIT 许可）改造而来，沿用了它的菜单栏外壳、全局快捷键和语音听写；Flytrap 本身源自 [malecks/zoidberg](https://github.com/malecks/zoidberg)。

由于重构较多（记忆整理流程、存储格式、界面和主题都是重写的），这个仓库没有以 GitHub fork 的形式发布，而是单独建仓；原项目的提交历史完整保留在本仓库里。部分目录和类型仍沿用上游的 `Flytrap` 名字，方便以后对照上游。

## 许可

[MIT](LICENSE)。保留了 Flytrap 原作者的版权声明。
