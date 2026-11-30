## 在 Posit Workbench（https://rstudio-p.beigenecorp.net/）中使用 Claude Code × Kiro：一键安装器

装好后，用 `claude-kiro` 启动的 Claude Code 会使用 Kiro 的模型；原来的 `claude` 照常使用，不受影响。需要 Kiro Pro 或以上订阅。

### 安装（只需一次，请用 RStudio）

1. 登录 https://rstudio-p.beigenecorp.net/ ，新建或打开一个 **RStudio** session。
2. 在右下角 **Files** 面板点 **Upload**，上传 `setup-claude-kiro.zip`（上传后会自动解压出 `setup-claude-kiro` 文件夹）。
3. 打开 `setup-claude-kiro/app.R`，点编辑器右上角的 **Run App**。
4. 按页面提示操作：安装 → 获取并保存 API key → 等进度条到 100%。

`setup-claude-kiro` 文件夹请保留，之后换模型或修复时还要用它打开安装页面。

### 使用

打开一个**新终端**（RStudio 的 Terminal 或 VS Code 的终端都可以），输入：

```bash
claude-kiro            # 启动
claude-kiro --resume   # 继续之前的对话
claude-kiro --yolo     # 跳过权限确认
claude-kiro update     # 升级代理程序
```

想换模型，重新打开安装页面，在左侧点 **⚙ Choose models**（不改也能用）。遇到问题重新打开安装页面点一次 Install 即可修复。
