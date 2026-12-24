<p align="center">
  <img src="Resources/AppIcon.png" width="112" height="112" alt="TrafficFloat 图标" />
</p>

<h1 align="center">TrafficFloat（流量与额度）</h1>

<p align="center">
  轻量的 macOS 顶栏监控小工具：一眼看清各家 AI 模型干活状态、订阅额度、Codex 账号池告警，以及可选的 VPN 套餐与网速。
</p>

<p align="center">
  <a href="README.md">English</a> | <strong>简体中文</strong>
</p>

---

## 核心功能

- **顶栏双弧小圆圈（`F O G C`）**：每个启用的模型对应一个小圆圈（上半短弧 = 5 小时额度，下半长弧 = 7 天额度）；活跃时自动亮灯——蓝色工作中、橙色等确认、绿色刚完成、红色出错。
- **顶栏悬停预览卡**：鼠标移到最顶栏的任意一个小圆圈上，**不用点击、不抢当前窗口焦点**，直接浮出该模型的正在运行/等确认对话、额度进度和 Codex 账号状态。
- **一屏详情面板**：左键点顶栏图标，4 张模型卡里直接列出进行中或等确认的对话（点任意一行就把 T3 Code 或 Antigravity 唤到最前面），同时展示额度、今日模型用量和服务出口国家。
- **Codex 异常告警**：可选接入 Magpie，监测账号池卡死、近 15 分钟未恢复 429（兜底切去 Gemini 也能抓到）和开启账号接近上限；自带开机/开盖唤醒 **25 秒宽限期**，减少假警报。
- **可自定义 & 中英双语**：设置页可随时开关任意模型圆环、改圆环字母和显示名称、切换界面语言（跟随系统 / 中文 / English），不用的数据源可以直接关闭。
- **可选桌面浮窗**：默认只常驻顶栏图标不挡画面，需要时可在面板或设置里切回桌面浮窗。

## 环境要求

- macOS 26.0 及以上
- Xcode 26+ 命令行工具（`glassEffect` 液态玻璃效果需要 macOS 26 SDK）
- **所有数据源都是可选的**：没装其中某个工具也能正常启动，不会报错或乱弹窗。

## 快速上手

### 方式一：直接下载安装包（推荐）

1. 打开 [GitHub Releases 页面](https://github.com/miwenfei-coder/TrafficFloat/releases/latest)，下载 **`TrafficFloat-v1.0.0-macOS-arm64.zip`**（适用于 Apple Silicon 芯片，macOS 26+）。
2. 解压后把 `TrafficFloat.app` 拖进 `/Applications`（或 `~/Applications`）。
3. 由于采用本地即席签名（未购买苹果付费开发者证书），首次打开如果提示“无法验证开发者”，在终端运行一行命令解除隔离即可：
   ```sh
   xattr -dr com.apple.quarantine /Applications/TrafficFloat.app
   ```
   （如果放在 `~/Applications`，把路径里的 `/Applications/` 换成 `~/Applications/`。）
4. 双击启动 `TrafficFloat.app`，在屏幕右上角顶栏即可看到圆环图标。

### 方式二：从源码编译

```sh
git clone https://github.com/miwenfei-coder/TrafficFloat.git
cd TrafficFloat

# 运行单元测试
swift test

# 编译、签名并安装到 ~/Applications/
./build-app.sh ~/Applications/TrafficFloat.app

# 启动
open ~/Applications/TrafficFloat.app
```

可选：用命令行开关登录自启（也可以直接在「设置…」里勾选）：

```sh
~/Applications/TrafficFloat.app/Contents/MacOS/TrafficFloat --login-item on
~/Applications/TrafficFloat.app/Contents/MacOS/TrafficFloat --login-item off
```

## 根据自己的模型与工具进行配置

打开面板底部或右键菜单里的 **「设置…」** 即可按需调整。

### 1. 模型圆环配置（开关 / 改字母 / 改名字）

4 个模型槽位都可以单独开关、修改 1–2 位圆环字母和显示名称，也可以一键 **「恢复默认」**：

| 默认字母 | 槽位键 | 默认名称 | 典型数据来源 |
| --- | --- | --- | --- |
| `F` | `factory` | `Factory` | Magpie 额度与用量 + T3 Code 活跃任务 |
| `O` | `codex` | `OpenAI` | Magpie Codex 账号池、429 日志 + T3 Code 活跃任务 |
| `G` | `agy-cli` | `Gemini` | 本机 Antigravity 守护进程 + T3 Code 活跃任务 |
| `C` | `seoul-claude` | `Claude` | 本机 `~/.claude` 或可选远端 SSH 主机 |

### 2. 可选数据源说明

每个数据源缺失时都会安静跳过，不会崩溃或误报红灯：

| 数据源 | 提供什么数据 | 是否必须 |
| --- | --- | --- |
| **Magpie**（`~/.local/bin/magpie`、`~/.config/magpie/`） | 订阅额度、今日请求与 token、Codex 账号池与 429 告警 | 可选 |
| **T3 Code**（`~/.t3/userdata/statev2.sqlite`，只读） | 进行中/等确认的对话标题与本地轮次 | 可选 |
| **Antigravity**（本机服务） | 实时 Gemini 5 小时 / 7 天额度与运行状态 | 可选 |
| **Claude Code**（本机 `~/.claude` 或远端 SSH） | 会话运行状态与今日轮次（只读时间戳） | 可选 |
| **FlClash**（`com.oixcloud.clash` / `com.follow.clash`） | VPN 套餐缓存、实时网速（控制器或 TUN 回落）、当前出口节点 | 可选 |

### 3. 可选：通过 SSH 监测远端 Claude Code

默认情况下，**远端 Claude SSH 主机**留空，软件会直接只读读取本机 `~/.claude` 目录，不会发起任何 SSH 连接。

如果你想监测另一台服务器上的 Claude Code：

1. 将仓库里的 [`scripts/remote-claude-status.example.py`](scripts/remote-claude-status.example.py) 复制到远端机器的 `~/.claude/scripts/read-trafficfloat-status.py`。
2. 设为只读可执行：
   ```sh
   chmod 0500 ~/.claude/scripts/read-trafficfloat-status.py
   ```
3. 确认免密 SSH 能直接运行：`ssh -o BatchMode=yes 你的主机名 "python3 ~/.claude/scripts/read-trafficfloat-status.py"`。
4. 在 TrafficFloat **「设置 → 数据源配置」** 里填上你的 SSH 主机名和脚本路径即可。如需自定义端口或 SSH 参数，请在 `~/.ssh/config` 中配置（主机名栏仅接受别名或 `user@host`，不填 `:端口`）。

### 4. 语言与账号别名

- **界面语言**：在 **「设置 → 外观与语言」** 选择 `跟随系统`、`中文` 或 `English`。
- **Codex 账号别名**（可选）：默认显示通用编号（英文 `Account 1` / `Account 2`，中文 `1 号` / `2 号`，按当前开启/关闭顺序编号），不会在界面、日志或状态文件里露完整邮箱。如果想给账号固定易读名字，可以在 `~/Library/Application Support/TrafficFloat/settings.json` 里添加 `codexAccountAliases`（键为小写邮箱 SHA-256 的前 16 位）：
  ```json
  {
    "codexAccountAliases": {
      "<小写邮箱 SHA-256 前 16 位>": "1 号"
    }
  }
  ```
- **本机 Claude 额度缓存**（可选）：留空 SSH 主机监测本机 Claude Code 时，会按需读取 `~/.claude/state/claude-quota.json`（格式：`{"readAt": "<ISO8601|时间戳>", "model": "<模型名>", "windows": [{"name": "5 hours", "usedPercent": 42.5, "resetsAt": "<ISO8601|时间戳|null>"}]}`）；没有此文件时仍可显示会话状态与今日轮次。

## 隐私与安全

- **仅提取必要字段**：绝不读取 `~/.claude/.credentials.json`。读取 `~/.config/magpie/providers.json`（仅上限规则）与 `~/.claude.json`（仅套餐类型与 2 位邮箱前缀）后只保留展示字段；读取 `~/.claude/history.jsonl` 时仅提取数字 `timestamp` 字段，忽略聊天正文。
- **本机服务令牌不出本机**：若运行了 FlClash 或 Antigravity，其本地控制密钥 / CSRF 令牌仅在内存中用于请求 `127.0.0.1` 本机接口，绝不保存、记录或外发。
- **邮箱自动脱敏**：标题、提示与状态文件自动遮蔽邮箱。
- **严格校验**：远端 SSH 主机名和脚本路径经过字符白名单校验，并在 `--` 之后传参，防止参数/命令注入。
- **只读数据库**：T3 Code 与 FlClash 的 SQLite 数据库一律以 `SQLITE_OPEN_READONLY` 只读打开。
- **单实例防双开**：使用 `flock` 锁定 `~/Library/Application Support/TrafficFloat/instance.lock`。

## 运行数据目录

所有配置与记录均保存在本机 `~/Library/Application Support/TrafficFloat/`（权限 `0600`）：

- `settings.json` — 界面语言、模型槽位、数据源开关、可选远端 SSH 主机与账号别名
- `events.jsonl` — 提醒历史记录
- `quota-alerts.json` / `codex-alert-state.json` — 提醒去重与冷却状态

## 开发与校验

```sh
swift test
git diff --check
python3 -m py_compile scripts/remote-claude-status.example.py
```

目录规范见 [`AGENTS.md`](AGENTS.md)，发布记录见 [`work-log.md`](work-log.md)，开源协议见 [`LICENSE`](LICENSE)（MIT）。
