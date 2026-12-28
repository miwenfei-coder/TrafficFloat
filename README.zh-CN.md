<p align="center">
  <img src="Resources/AppIcon.png" width="112" height="112" alt="FLOW 图标" />
</p>

<h1 align="center">FLOW</h1>

<p align="center">
  轻量的 macOS 顶栏监控小工具：一眼看清各家 AI 模型干活状态、订阅额度、Codex 账号池告警，以及可选的 VPN 套餐与网速。
</p>

<p align="center">
  <a href="README.md">English</a> | <strong>简体中文</strong>
</p>

---

## 单机与双机内存监控

可选巡检每 30 秒采样一次，退出 FLOW 后仍会独立提醒。需要 macOS 命令行工具提供的 `/usr/bin/python3`。请先将 FLOW.app 放到用户的 Applications 目录，配置前退出 FLOW，完成后重新打开。如果安装在 /Applications，请相应调整路径。

```sh
setup="$HOME/Applications/FLOW.app/Contents/Resources/memory/setup_flow.py"
/usr/bin/python3 -IB "$setup" install
```

安装后默认**只看本机**。菜单栏面板和浮窗显示内存压力、物理内存总量、Swap 已用量和占用前三的进程。占用按 macOS top 的 MEM 计算，可能高于物理内存。对端读取失败会标明离线，并清除面板上的上次读数。超过 90 秒的数据标为过期，不再触发提醒。

采样失败会重试一次，连续三轮采样不完整才报监控异常，连续两轮恢复正常后只通知一次。即使进程列表缺失，严重内存压力仍可触发提醒。本机诊断文件 `~/.local/state/flow-memory/diagnostics.jsonl` 最多保留 128 条记录，仅含时间、阶段、耗时、结果类型与尝试次数，不保存进程名、PID、命令行或原始错误。

双向查看时，两台 Mac 都安装巡检，并事先核验两个方向的 SSH 主机密钥和免交互登录。A 上填 B 的可信别名，B 上填 A 的可信别名。将下面的示例换成本机已有的 SSH 别名。

```sh
/usr/bin/python3 -IB "$setup" peer other-mac
```

FLOW 不修改 SSH 配置、不开监听端口、不授予新权限。连接沿用已有 SSH 配置和权限，每 20 秒仅读取对端固定摘要。摘要包括采样时间、压力、内存、Swap、前三进程名、PID、占用量和简短告警。告警也可能包含其他异常进程名。不会采集命令行或文件路径。跨机提醒仅在连接正常时可用。本地巡检在 `~/.local/state/flow-memory/` 保存私有摘要，若 FLOW 在 5 秒内没有接手，则由巡检发出通知。不会自动结束进程。

压力严重立即提醒，压力警告连续两次才提醒。单进程达到 8 GiB 且约一分钟增长至少 2 GiB、连续两次达到 24 GiB，或超过物理内存时提醒。Swap 存量本身不触发告警。重复提醒冷却 30 分钟，严重程度升级可提前通知。

只想停止读取对端时，退出 FLOW 后运行第一条。要卸载巡检则运行第二条，任务和状态会归档到废纸篓。升级巡检时先卸载，再重新安装并选择对端。

```sh
/usr/bin/python3 -IB "$setup" local
/usr/bin/python3 -IB "$setup" uninstall
```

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

### 下载与版本兼容

下载 [FLOW v1.1.1](https://github.com/miwenfei-coder/TrafficFloat/releases/tag/v1.1.1) 的 Apple Silicon 压缩包，核对 SHA-256 后解压。退出旧版，将 FLOW.app 放入用户的 Applications 目录。保留旧版用于回退，两版共用配置和单实例锁。应用使用临时签名，未经 Apple 公证。

### 方式二：从源码编译

```sh
git clone https://github.com/miwenfei-coder/TrafficFloat.git
cd TrafficFloat

# 运行单元测试
swift test

# 编译、签名并安装到 ~/Applications/
./build-app.sh ~/Applications/FLOW.app

# 启动
open ~/Applications/FLOW.app
```

可选：用命令行开关登录自启（也可以直接在「设置…」里勾选）：

```sh
~/Applications/FLOW.app/Contents/MacOS/TrafficFloat --login-item on
~/Applications/FLOW.app/Contents/MacOS/TrafficFloat --login-item off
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
4. 在 FLOW **「设置 → 数据源配置」** 里填上你的 SSH 主机名和脚本路径即可。如需自定义端口或 SSH 参数，请在 `~/.ssh/config` 中配置（主机名栏仅接受别名或 `user@host`，不填 `:端口`）。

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
