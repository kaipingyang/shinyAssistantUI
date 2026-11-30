# 手动配置 Claude Code × Kiro（不用安装页面）

这份文档把安装页面（`app.R`）做的每一步拆成终端命令，适合想自己动手、或者没有 R / Shiny 的人。
结果和用安装页面完全一样：装好后用 `claude-kiro` 启动的 Claude Code 使用 Kiro 的模型，原来的 `claude` 不受影响。

- 所有命令都在**终端**里执行，用你自己的账号，不需要 root。
- 所有东西都装在你的 home 目录下：`~/.local/bin`、`~/.local/opt/kiro-rs`、`~/.bashrc` 里的一行。
- 下文的 `<解压目录>` 指 `setup-claude-kiro.zip` 解压出来的 `setup-claude-kiro` 文件夹，例如 `~/setup-claude-kiro`。

---

## 第 0 步：确认环境

需要 Linux（x86_64 或 arm64），并且下面这些命令都在：

```bash
for t in bash python3 curl flock tar sha256sum; do command -v $t >/dev/null || echo "缺少: $t"; done
```

没有任何输出就说明都有。缺哪个请找 IT 装上。

还需要：一个 Kiro **Pro / Pro+ / Pro Max / Power** 订阅；网络能访问 github.com 和 Kiro。

## 第 1 步：安装 Claude Code（已装可跳过）

```bash
command -v claude || ls ~/.local/bin/claude 2>/dev/null
```

有输出说明已经装了，跳到第 2 步。否则：

```bash
curl -fsSL https://claude.ai/install.sh | bash
```

## 第 2 步：让 `~/.local/bin` 在 PATH 里

Claude Code、`claude-kiro` 都装在 `~/.local/bin`。检查 `~/.bashrc` 里有没有这一行，没有就加上：

```bash
grep -q '.local/bin' ~/.bashrc || printf '\nexport PATH="$HOME/.local/bin:$PATH"\n' >> ~/.bashrc
export PATH="$HOME/.local/bin:$PATH"
```

## 第 3 步：跳过 Claude Code 首次登录界面

用 Kiro 时不需要登录 Anthropic 账号。下面的命令只在 `~/.claude.json` 里加一个字段，其他内容保留：

```bash
python3 - <<'PY'
import json, os
p = os.path.expanduser("~/.claude.json")
d = json.load(open(p)) if os.path.exists(p) and os.path.getsize(p) > 0 else {}
d["hasCompletedOnboarding"] = True
json.dump(d, open(p + ".tmp", "w"), indent=2)
os.replace(p + ".tmp", p)
print("ok")
PY
```

## 第 4 步：安装 `claude-kiro` 命令

```bash
mkdir -p ~/.local/bin
install -m 755 <解压目录>/bin/claude-kiro ~/.local/bin/claude-kiro
claude-kiro --help | head -3
```

## 第 5 步：安装 kiro.rs 代理

```bash
claude-kiro --install
```

它会从 kiro.rs 的 GitHub Releases 下载最新版，按发布方提供的 SHA256 校验后装到 `~/.local/opt/kiro-rs/`。完成后：

```bash
claude-kiro --status      # installed 和 latest 应该一样
```

## 第 6 步：保存 Kiro API key

1. 打开 https://app.kiro.dev/settings/api-keys ，登录，新建一个 key，**马上复制**（以 `ksk_` 开头，只显示一次）。
2. 先看看 `~/.bashrc` 里是不是已经有 key 了：

   ```bash
   grep -c 'KIRO_API_KEY=' ~/.bashrc
   ```

   - 输出 `0`：执行下面的命令，粘贴 key 后回车（输入时屏幕上不显示，也不会进命令历史）：

     ```bash
     read -rs -p 'Kiro API key: ' k; echo
     printf "\n# Kiro API key (read by claude-kiro; new terminals pass it to kiro-cli)\nexport KIRO_API_KEY='%s'\n" "$k" >> ~/.bashrc
     unset k
     ```

   - 输出不是 `0`：已经有一行了，用编辑器打开 `~/.bashrc`，把 `export KIRO_API_KEY=` 那一行的值换成新 key。

3. 确认 `claude-kiro` 读到了（只显示来源，不显示 key）：

   ```bash
   claude-kiro --key-status
   ```

   应该看到 `KEY|used|bashrc`。如果还有 `KEY|other|renviron|different`，说明 `~/.Renviron` 里有一个旧 key，现在没有被使用，不需要可以删掉那一行。

> ⚠️ 不要用 `echo ksk_... >> ~/.bashrc` 这种写法，key 会留在命令历史里。把 `.bashrc` 发给别人参考之前，先删掉这一行。

## 第 7 步：测试

先测代理和模型（1–2 秒）：

```bash
claude-kiro --probe claude-opus-5.5
```

应该看到 `PROBE|claude-opus-5.5|OK|…ms`。第一次运行时前面会多一行 `claude-kiro: created … config.json and … claude-settings.json`，这是在生成本机代理的配置，属于正常现象。

再完整测一次 Claude Code（约 10 秒）：

```bash
cd "$(mktemp -d)" && claude-kiro -p "Reply with exactly one word: OK" < /dev/null; cd - >/dev/null
```

最后一行应该是 `OK`。

## 第 8 步：开始使用

打开一个**新终端**：

```bash
claude-kiro            # 启动
claude-kiro --resume   # 继续之前的对话
claude-kiro --yolo     # 跳过权限确认
```

---

## 可选：更换模型

不改也能用，第一次运行时已经配好了默认模型：

```bash
claude-kiro --default-models
```

模型设置在 `~/.local/opt/kiro-rs/claude-settings.json`（只有 `claude-kiro` 读它；第 7 步第一次运行时生成）。想换的话，先测一下新模型能不能用：

```bash
claude-kiro --probe claude-sonnet-5.5
```

然后用下面的命令改（四个参数依次是：启动时的默认模型、Opus 档、Sonnet 档、Haiku 档；Haiku 档用于后台小任务，建议选便宜的）。它只改模型这几项，其他内容不动：

```bash
python3 - claude-opus-5.5 claude-opus-5.5 claude-sonnet-5.5 claude-haiku-4.5 <<'PY'
import json, os, sys
p = os.path.expanduser("~/.local/opt/kiro-rs/claude-settings.json")
main, opus, sonnet, haiku = sys.argv[1:5]
d = json.load(open(p))
d["env"].update({"ANTHROPIC_MODEL": main, "ANTHROPIC_DEFAULT_OPUS_MODEL": opus,
                 "ANTHROPIC_DEFAULT_SONNET_MODEL": sonnet, "ANTHROPIC_DEFAULT_HAIKU_MODEL": haiku,
                 "ANTHROPIC_SMALL_FAST_MODEL": haiku})
fd = os.open(p + ".tmp", os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
with os.fdopen(fd, "w") as f:
    json.dump(d, f, indent=2)
os.replace(p + ".tmp", p)
print("ok")
PY
```

对之后新开的 `claude-kiro` 生效。可用的 Claude 模型名：如果装了 kiro-cli，用 `claude-kiro --with-key kiro-cli chat --list-models` 查看；否则常用的有 `claude-opus-5.5`、`claude-sonnet-5.5`、`claude-sonnet-5`、`claude-opus-4.8`、`claude-haiku-4.5`。

> 这个文件里还有 `ANTHROPIC_BASE_URL` 和 `ANTHROPIC_AUTH_TOKEN`（本机代理的地址和访问密钥），不要改动。

## 日常维护

| 想做什么 | 命令 |
|---|---|
| 升级 kiro.rs 代理 | `claude-kiro update` |
| 退回上一个版本 | `claude-kiro --rollback` |
| 查看代理版本 | `claude-kiro --status` |
| 换 key | 改 `~/.bashrc` 里 `export KIRO_API_KEY=` 那一行，然后 `claude-kiro --key-status` 确认 |
| 升级 `claude-kiro` 本身 | 拿到新的压缩包后，重做第 4 步 |

## 卸载

```bash
rm -f  ~/.local/bin/claude-kiro
rm -rf ~/.local/opt/kiro-rs ~/.local/share/claude-kiro-setup
```

再用编辑器删掉 `~/.bashrc` 里 `export KIRO_API_KEY=` 那一行（以及上面的注释行）。Claude Code 本身和 `~/.claude/` 不受影响。

## 遇到问题

| 现象 | 处理 |
|---|---|
| `no Kiro API key found` | 重做第 6 步，用 `claude-kiro --key-status` 确认 |
| `--probe` 显示 `FAIL` | 换一个模型名再试；都失败的话检查 key 是否有效、订阅是否支持 API key |
| `claude-kiro` 启动后没有回复 | 先 `claude-kiro update` 升级代理，再做第 7 步 |
| 想看代理日志 | `~/.local/opt/kiro-rs/hosts/$(hostname -s)/kiro-rs.log` |
