# 安全问题 / Security

如果你发现结绳的安全问题（例如可能泄露记忆内容、密钥，或让其他程序越权读写记忆库），请不要公开提 Issue，改用 GitHub 的私密漏洞报告：在本仓库的 **Security → Report a vulnerability** 提交。

请尽量写清：

- 受影响的版本或提交；
- 复现步骤；
- 可能的影响。

If you find a security issue, please do not open a public issue. Use GitHub's private vulnerability reporting instead (**Security → Report a vulnerability** in this repository), with the affected version, steps to reproduce, and the impact.

## 范围 / Scope

- 结绳只在本机读写你选的记忆库文件夹，不上传任何内容；模型请求只发往你在设置里填的接口地址。
- 接口密钥保存在 macOS 钥匙串里，不会写进设置文件、记忆库或仓库。
- `knot-mcp` 只能读写记忆库根目录下的 `.md` 文件。

Knot only reads and writes the memory folder you choose and sends model requests only to the endpoint you configure. The API key is stored in the macOS Keychain. `knot-mcp` is limited to `.md` files inside the memory root.
