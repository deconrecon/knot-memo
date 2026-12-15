# 参与贡献 / Contributing

欢迎提 Issue 和 PR。这是作者自用的小工具，小而专注的改动最容易合入。

## 提交 PR 之前

```bash
bash scripts/test.sh        # 跑测试（只装了 Command Line Tools 也能跑）
bash scripts/build-app.sh   # 打包成 build/Knot.app
```

用完整 Xcode 的话，直接 `swift test` 也可以。

## 约定

- 界面文字都走 `KnotCore/I18n/L10n.swift`，中英文都要有。
- 改动上游 Flytrap 的文件时，在改动处标注 `// KNOT-HOOK`，方便以后对照上游。
- 测试和文档只用通用示例，不写真实的人名、路径、主机名、邮箱和密钥。
- 界面改动请附截图。离屏渲染全部状态：`KNOT_DEBUG_GALLERY_DIR=/tmp/knot-gallery build/Knot.app/Contents/MacOS/Knot`。

---

Issues and PRs are welcome; small, focused changes land fastest. Run `bash scripts/test.sh` and `bash scripts/build-app.sh` before opening a PR, keep all UI strings in `L10n.swift` (Chinese and English), mark edits to upstream Flytrap files with `// KNOT-HOOK`, use only generic examples in tests and docs, and attach screenshots for UI changes.
