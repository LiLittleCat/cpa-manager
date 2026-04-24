# CLIProxyAPI 本地脚本使用说明 (`cpa`)

本目录提供一个整合脚本 `cpa.ps1`（以及 `cpa.cmd` 包装器），用于在 Windows
上便捷地管理 `cli-proxy-api.exe`：更新、启动、停止、查询状态、OAuth 登录。

> 脚本与 `cli-proxy-api.exe`、`config.yaml` 位于同一目录。所有命令都从该
> 目录下执行。把该目录加入 `PATH` 之后即可在任意位置直接敲 `cpa`。

---

## 快速上手

```powershell
# 两种调用方式
.\cpa.cmd <command> [options]        # 推荐：自动带 ExecutionPolicy Bypass
powershell -ExecutionPolicy Bypass -File .\cpa.ps1 <command> [options]

# 不带任何参数 -> 打开交互式菜单
.\cpa.cmd
```

交互菜单示例：

```
==== CLI Proxy API Controller ====
Version: v6.9.36   Status: running (PID 26220) http://localhost:8317

  [1] update           - pull latest release
  [2] update --force   - reinstall current release
  [3] start (bg)       - launch in background
  [4] start (fg)       - launch in foreground
  [5] start --tui      - terminal UI
  [6] stop
  [7] restart (bg)
  [8] status
  [9] backup           - snapshot config + auth-dir
  [l] list backups
  [0] exit
Select:
```

---

## 子命令一览

| 命令 | 作用 |
|---|---|
| `cpa update`   | 拉取最新 Release，校验 SHA-256，保留 `config.yaml`，并与新 `config.example.yaml` 做差异化合并 |
| `cpa start`    | 启动 `cli-proxy-api.exe`（前台 / 后台 / TUI） |
| `cpa stop`     | 终止正在运行的实例 |
| `cpa restart`  | 先 stop 再 start |
| `cpa status`   | 显示已安装版本、运行 PID、监听端口 |
| `cpa version`  | 对比本地安装版本与 GitHub 最新（或指定 tag）版本 |
| `cpa backup`   | 备份 `config.yaml` + `auth-dir` 为 `./backups/cpa-*.zip`，支持列表/恢复 |
| `cpa help`     | 打印完整帮助 |

> 登录（Google / Claude / Codex 等 OAuth）直接调用原生二进制即可，`cpa` 不
> 再代理：`.\cli-proxy-api.exe -login` / `-claude-login` / `-codex-login` …

---

## `cpa update`

### 行为

1. 调用 GitHub API 解析目标版本（默认最新，或 `-Version <tag>` 指定）。
2. 自动识别 `amd64` / `arm64`，下载对应 zip + `checksums.txt`，**校验 SHA-256**。
3. 停止正在运行的服务（`-NoStop` 可阻止；被锁定则失败）。
4. 把旧二进制备份为 `cli-proxy-api.exe.bak`，失败自动回滚。
5. 解压覆盖，**`config.yaml` 永不覆盖**（`config.example.yaml` 会刷新）。
6. **Diff `config.example.yaml`（旧 vs 新）并同步用户 `config.yaml`：**
   - **新增键** → 自动写入 `config.yaml`（含对应注释块），写入前备份为 `config.yaml.bak`
   - **删除键** → 仅提示，不改用户文件
   - **默认值变更** → 仅提示，不改用户文件
7. 运行 `cli-proxy-api.exe --version` 确认版本。

### 参数

| 参数 | 说明 |
|---|---|
| `-Version <tag>` | 指定发布标签（如 `v6.9.36`），缺省取最新 |
| `-Force`         | 即使版本相同也强制重装 |
| `-Restart`       | 若脚本停止过服务，更新完成后自动拉起 |
| `-NoStop`        | 不允许停止运行中的实例 |
| `-Proxy <url>`   | GitHub 请求使用 HTTP/HTTPS 代理 |
| `-KeepArchive`   | 保留下载的 zip 与 `checksums.txt` |
| `-SkipConfigSync`| 跳过配置 diff/合并步骤 |

### 示例

```powershell
cpa update                           # 更新到最新
cpa update -Force                    # 强制重装当前版本
cpa update -Version v6.9.30 -Restart # 固定版本并重启
cpa update -Proxy http://127.0.0.1:7890
cpa update -SkipConfigSync           # 跳过 config.yaml 同步
```

### 回滚

```powershell
cpa stop
Move-Item .\cli-proxy-api.exe.bak .\cli-proxy-api.exe -Force
# 如果 config.yaml 也被合并修改过：
Move-Item .\config.yaml.bak          .\config.yaml          -Force
```

---

## `cpa start`

### 行为

- 启动前检测已有实例，默认**拒绝二次启动**（`-Force` 可替换）。
- 从 `config.yaml` 读取 `port` / `tls.enable`，打印监听地址。
- 后台模式自动把 stdout/stderr 写入 `cli-proxy-api.log` / `.log.err`，
  上一次日志滚动为 `.log.1`。

### 参数

| 参数 | 说明 |
|---|---|
| `-Background`     | 后台静默运行（隐藏窗口），日志写入 `-LogFile` |
| `-Tui`            | 终端管理 UI（等价 `-tui`） |
| `-Standalone`     | 搭配 `-Tui`，同时启动嵌入式本地服务 |
| `-Config <path>`  | 自定义配置文件路径，默认 `.\config.yaml` |
| `-LogFile <path>` | 后台日志路径，默认 `.\cli-proxy-api.log` |
| `-ExtraArgs ...`  | 透传额外参数给 `cli-proxy-api.exe` |
| `-Force`          | 先终止已运行实例再启动 |

### 示例

```powershell
cpa start                      # 前台，Ctrl+C 结束
cpa start -Background          # 后台常驻
cpa start -Tui                 # TUI
cpa start -Tui -Standalone     # TUI + 嵌入式服务
cpa start -Config .\config.dev.yaml
cpa start -Force -Background   # 替换当前实例
cpa start -ExtraArgs '-oauth-callback-port','8085'
```

---

## `cpa stop` / `cpa restart` / `cpa status`

```powershell
cpa stop                # 终止所有 cli-proxy-api.exe
cpa restart             # 等价 stop + start (前台)
cpa restart -Background # 停止后以后台模式启动
cpa status              # 版本 + 运行状态 + 监听端口
```

---

## `cpa version`

对比本地安装版本与 GitHub 远端版本。

```powershell
cpa version                  # 本地 vs 最新 release
cpa version -Tag v6.9.30     # 本地 vs 指定 tag
cpa version -Proxy http://127.0.0.1:7890
```

输出示例：

```
[cpa ] Installed : v6.9.36
[cpa ] Fetching latest release from GitHub ...
[cpa ] Remote    : v6.9.36  (published 2026-04-23T23:27:30Z)
[ ok ] Up to date.
```

当本地版本落后时会提示 `cpa update` 升级命令。

---

## `cpa backup`

### 行为

- 从 `config.yaml` 解析 `auth-dir`（默认 `~/.cli-proxy-api`），把它和
  `config.yaml` 一起压缩为 `./backups/cpa-YYYYMMDD-HHMMSS[-Name].zip`。
- `-List` 仅列出现有备份。
- `-Restore <file>` 解压备份覆盖 `config.yaml` 与 `auth-dir`：
  - 必须先 `cpa stop`，否则拒绝恢复。
  - 恢复前会先自动再做一次 `pre-restore-*.zip` 安全快照。
  - 需要在终端输入 `YES` 二次确认。

### 参数

| 参数 | 说明 |
|---|---|
| `-Name <tag>`    | 给新建备份附加标签，如 `cpa-...-pre-v7.zip` |
| `-Dir <path>`    | 自定义备份目录，默认 `.\backups` |
| `-List`          | 列出现有备份（按修改时间降序） |
| `-Restore <file>`| 从指定备份恢复（文件名或绝对路径） |

### 示例

```powershell
cpa backup                       # 立刻备份到 .\backups\
cpa backup -Name pre-v7          # 带标签
cpa backup -Dir D:\cpa-archives  # 写到别的目录
cpa backup -List
cpa stop
cpa backup -Restore cpa-20260424-120000-pre-v7.zip
```

### 备份包内容

```
cpa-<ts>.zip
├── config.yaml        # 根目录下的用户配置
└── auth-dir\          # 解析后的 auth-dir 下全部内容
    ├── *.json         # OAuth 凭据
    └── logs\...       # 运行日志（占大头；如需精简可手动清理）
```

> 登录：不再由 `cpa` 封装。直接运行 `./cli-proxy-api.exe -login`
> （或 `-claude-login` / `-codex-login` / `-antigravity-login` /
> `-iflow-login` / `-kimi-login` / `-codex-device-login` 等）。

---

## 典型工作流

```powershell
# 更新并后台启动
cpa update -Restart

# 或：显式三步
cpa stop
cpa update
cpa start -Background

# 查看运行情况
cpa status
```

## 加入 PATH

把 `D:\software\CLIProxyAPI` 加到环境变量 `PATH`，之后任何终端都可以直接
输入 `cpa`（通过 `cpa.cmd` 包装器自动调用 PowerShell）。

---

## 短参数（Prefix Matching）

所有子命令参数都支持**前缀匹配**：只要你写的短名在该子命令里**唯一匹配**
一个参数，就自动展开为完整名。以下是当前各子命令的可用短写：

| 子命令   | 短写   | 展开              |
|----------|--------|-------------------|
| version  | `-t`   | `-Tag`            |
| version  | `-p`   | `-Proxy`          |
| update   | `-v`   | `-Version`        |
| update   | `-f`   | `-Force`          |
| update   | `-r`   | `-Restart`        |
| update   | `-n`   | `-NoStop`         |
| update   | `-p`   | `-Proxy`          |
| update   | `-k`   | `-KeepArchive`    |
| update   | `-sk`  | `-SkipConfigSync` |
| start    | `-b`   | `-Background`     |
| start    | `-t`   | `-Tui`            |
| start    | `-s`   | `-Standalone`     |
| start    | `-c`   | `-Config`         |
| start    | `-l`   | `-LogFile`        |
| start    | `-e`   | `-ExtraArgs`      |
| start    | `-f`   | `-Force`          |
| restart  | `-b`   | `-Background`     |
| backup   | `-n`   | `-Name`           |
| backup   | `-d`   | `-Dir`            |
| backup   | `-l`   | `-List`           |
| backup   | `-r`   | `-Restore`        |

**消歧规则**：同一子命令内若多个参数首字母相同，必须写够字符让前缀唯一。
例如 `update` 的 `SkipConfigSync` 以 `S` 开头，但没有别的 `S*` 参数冲突，
目前 `-s` 也能用；为清晰起见推荐 `-sk`。

### 示例

```powershell
cpa update -f                    # == cpa update -Force
cpa update -f -v v6.9.30         # == cpa update -Force -Version v6.9.30
cpa version -t v6.9.30           # == cpa version -Tag v6.9.30
cpa start -b -f                  # == cpa start -Background -Force
cpa backup -n pre-v7             # == cpa backup -Name pre-v7
cpa backup -l                    # == cpa backup -List
```

> 子命令名本身不走前缀匹配，必须写全（`update`/`start`/`stop`/`restart`/
> `status`/`version`/`backup`/`help`）。
