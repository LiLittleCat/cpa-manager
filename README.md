# cpa-manager

跨平台（**Windows / macOS / Linux**）的 [CLIProxyAPI](https://github.com/router-for-me/CLIProxyAPI)
单脚本控制器：`install` / `update` / `uninstall` / `start` / `stop` /
`restart` / `status` / `version` / `backup`。

仓库里每个操作系统各一个脚本，**API 等价**，参数风格贴合各自平台习惯：

| 平台 | 入口 | 备注 |
|---|---|---|
| Windows | `cpa.ps1` + `cpa.cmd`         | PowerShell 5+；`cpa.cmd` 自动带 `-ExecutionPolicy Bypass` |
| macOS   | `cpa.sh`                      | 依赖 `bash` (系统自带 3.2 够用) + `curl` + `tar` + `shasum` |
| Linux   | `cpa.sh`                      | 依赖 `bash` + `curl` + `tar` + `sha256sum` |
| FreeBSD | `cpa.sh`                      | 同上，`sha256` 或 `shasum` 均可 |

> Windows 用 `-Background`、`-Force` 这种 PowerShell 原生的驼峰开关；
> 其它系统用 `--background`、`--force` 或短形式 `-b`、`-f`。
> 子命令本身（`install` / `update` / …）所有平台一致。

### Release 资源对应表

CLIProxyAPI 的 Release 页面每次会发布 8 个二进制包 + `checksums.txt`。
脚本按当前 OS / 架构自动挑对的那一个，不用手动选：

| 当前系统                            | `uname -s` / PS 探测 | `uname -m` / PS 探测 | 用哪个脚本  | 拉下来的资源                                  | 解包方式 |
|---|---|---|---|---|---|
| Windows (x64, 绝大多数 PC)          | —                    | `AMD64`              | `cpa.ps1` | `CLIProxyAPI_<ver>_windows_amd64.zip`    | `Expand-Archive` |
| Windows on ARM (Surface Pro X 等)   | —                    | `ARM64`              | `cpa.ps1` | `CLIProxyAPI_<ver>_windows_arm64.zip`    | `Expand-Archive` |
| macOS Intel                         | `Darwin`             | `x86_64`             | `cpa.sh`  | `CLIProxyAPI_<ver>_darwin_amd64.tar.gz`  | `tar -xzf` |
| macOS Apple Silicon (M1/M2/M3/M4)   | `Darwin`             | `arm64`              | `cpa.sh`  | `CLIProxyAPI_<ver>_darwin_arm64.tar.gz`  | `tar -xzf` |
| Linux x86-64                        | `Linux`              | `x86_64`             | `cpa.sh`  | `CLIProxyAPI_<ver>_linux_amd64.tar.gz`   | `tar -xzf` |
| Linux ARM64（树莓派 4/5、ARM 云机） | `Linux`              | `aarch64`            | `cpa.sh`  | `CLIProxyAPI_<ver>_linux_arm64.tar.gz`   | `tar -xzf` |
| FreeBSD amd64                       | `FreeBSD`            | `amd64`              | `cpa.sh`  | `CLIProxyAPI_<ver>_freebsd_amd64.tar.gz` | `tar -xzf` |
| FreeBSD arm64                       | `FreeBSD`            | `aarch64`            | `cpa.sh`  | `CLIProxyAPI_<ver>_freebsd_arm64.tar.gz` | `tar -xzf` |

**不要下 Linux 32 位（`i386` / `armv7`）、Intel macOS 下载 `darwin_arm64`
这种交叉情况**——Release 页面没有 32 位包，脚本的 `detect_arch`
在不认识的架构上会直接报错退出，避免误装。

所有下载都会对照 `checksums.txt` 做 **SHA-256 校验**，校验失败立即终止。

---

## 场景 A：从零开始（推荐）

clone 或复制本仓库到任意位置，然后直接 `cpa install`，把 `cli-proxy-api`
（Windows 是 `cli-proxy-api.exe`）等文件下载到 **cpa-manager 目录自身**。

### Windows

```powershell
git clone https://github.com/<you>/cpa-manager.git
cd cpa-manager
.\cpa.cmd install -AddToPath
# 下载 Release -> 校验 SHA-256 -> 解压到当前目录 ->
# 从 config.example.yaml 生成 config.yaml，把 cpa-manager 写进用户 PATH
```

### macOS / Linux

```bash
git clone https://github.com/<you>/cpa-manager.git
cd cpa-manager
chmod +x cpa.sh
./cpa.sh install --add-to-path
# 等价动作：下载 -> 校验 -> 解压 -> 生成 config.yaml ->
# 在 ~/.local/bin/cpa (或 /usr/local/bin/cpa) 建一条软链
```

之后典型流程（Windows 示例，`*nix` 把 `-Background` 换成 `--background`）：

```powershell
cpa status                      # 看版本 / 安装路径 / 运行状态
$EDITOR .\config.yaml           # 编辑端口、API key 等
.\cli-proxy-api.exe -login      # OAuth 登录（可选）
cpa start -Background
```

此时目录结构：

```
cpa-manager/
├── cpa.ps1, cpa.cmd, cpa.sh, README.md, .gitignore   # 管理脚本（git 追踪）
├── cli-proxy-api(.exe)                                # .gitignore 过滤
├── config.yaml, config.example.yaml                   # .gitignore 过滤
├── LICENSE, README_CN.md                              # 来自 Release
└── backups/                                           # cpa backup 写这里
```

`.gitignore` 已把 Release 产物全部排除，不会污染 git 历史。

---

## 场景 B：已经装好 CLIProxyAPI，只想套上 cpa 管理它

假设你的 `cli-proxy-api.exe` 已经在别的目录（例如 `D:\apps\cliproxy\`）——
不用搬动，告诉 `cpa` 去哪找就行：

### 方式 1：把 cpa-manager 放进那个目录当子目录

```
D:\apps\cliproxy\
├── cli-proxy-api.exe
├── config.yaml
└── cpa-manager\        <-- clone / copy 进去
```

`cpa.ps1` 自动探测到**父目录**里有 `cli-proxy-api.exe`，直接接管。

### 方式 2：环境变量指向现有安装

Windows（PowerShell）：

```powershell
# 当前会话
$env:CPA_INSTALL_DIR = 'D:\apps\cliproxy'
cpa status

# 永久（用户级）
[Environment]::SetEnvironmentVariable('CPA_INSTALL_DIR', 'D:\apps\cliproxy', 'User')
```

macOS / Linux（bash / zsh）：

```bash
# 当前会话
export CPA_INSTALL_DIR=/opt/cliproxy
cpa status

# 永久：写进 ~/.bashrc / ~/.zshrc
echo 'export CPA_INSTALL_DIR=/opt/cliproxy' >> ~/.zshrc
```

`CPA_INSTALL_DIR` 优先级最高，覆盖任何自动探测。

---

## `InstallDir` 解析规则

`cpa.ps1` / `cpa.sh` 按以下顺序决定 `cli-proxy-api[.exe]` 的所在目录：

1. `$CPA_INSTALL_DIR`（存在且路径有效时）
2. 脚本自身所在目录（若里面已有 `cli-proxy-api[.exe]` / `config.yaml` / `config.example.yaml`）
3. 脚本所在目录的**父目录**（同样的 marker 判断）
4. 兜底：脚本自身所在目录

所以：

- 干净 clone → 规则 4 命中 → `cpa install` 把文件下到 cpa-manager 自己（之后规则 2 命中，稳定）
- 放进已有安装目录当子目录 → 规则 3 命中
- 任意位置 + 指定 `CPA_INSTALL_DIR` → 规则 1 命中

任何时候都可以 `cpa status` 看当前 `cpa` 在管哪个目录。

---

## 跨平台差异速查

绝大多数语义一致，下面几处按平台略有差别：

| 方面 | Windows (`cpa.ps1`) | macOS / Linux (`cpa.sh`) |
|---|---|---|
| 参数前缀 | `-Foo` / 短前缀 `-F` | `--foo` / 短形式 `-f` |
| 二进制 | `cli-proxy-api.exe` | `cli-proxy-api` |
| Release 包 | `…_windows_<arch>.zip`（`Expand-Archive`） | `…_{linux,darwin}_<arch>.tar.gz`（`tar -xzf`） |
| 备份格式 | `cpa-*.zip`（`Compress-Archive`） | `cpa-*.tar.gz`（`tar -czf`） |
| 后台进程 | `Start-Process -WindowStyle Hidden` + `Get-Process` | `nohup … &` + `cli-proxy-api.pid` |
| 配置 diff | 自动解析 `config.example.yaml` 增量并合并进 `config.yaml` | 仅打印 `diff -u` 供人工合并（shell 下不做 YAML 解析） |
| PATH 集成 | 写**用户级** `PATH` | 在 `~/.local/bin/cpa` 或 `/usr/local/bin/cpa` 放一个指向 `cpa.sh` 的软链 |
| OAuth 登录 | `.\cli-proxy-api.exe -login` | `./cli-proxy-api -login` |

其他（端口解析、auth-dir 定位、`~/.cli-proxy-api` + `~/cliproxyapi`
双清理、`CPA_INSTALL_DIR` 覆盖）完全一致。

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
| `cpa install`   | 首次安装：下载 Release，若无 `config.yaml` 则从 `config.example.yaml` 生成，可选加入 PATH |
| `cpa update`    | 拉取最新 Release，校验 SHA-256，保留 `config.yaml`，并与新 `config.example.yaml` 做差异化合并 |
| `cpa uninstall` | 停止服务并移除 Release 产物；默认保留用户数据（`config.yaml`、`auth-dir`、`backups/`） |
| `cpa start`     | 启动 `cli-proxy-api.exe`（前台 / 后台 / TUI） |
| `cpa stop`      | 终止正在运行的实例 |
| `cpa restart`   | 先 stop 再 start |
| `cpa status`    | 显示已安装版本、运行 PID、监听端口 |
| `cpa version`   | 对比本地安装版本与 GitHub 最新（或指定 tag）版本 |
| `cpa backup`    | 备份 `config.yaml` + `auth-dir` 为 `./backups/cpa-*.zip`，支持列表/恢复 |
| `cpa help`      | 打印完整帮助 |

> 登录（Google / Claude / Codex 等 OAuth）直接调用原生二进制即可，`cpa` 不
> 再代理：`.\cli-proxy-api.exe -login` / `-claude-login` / `-codex-login` …

---

## `cpa install`

适合**从零开始**——目录里只有 `cpa.ps1` + `cpa.cmd` 时使用。

### 行为

1. 如果 `cli-proxy-api.exe` 已存在，拒绝执行（提示用 `cpa update` 或
   `cpa install -Force`）。
2. 调用与 `update` 相同的下载 / SHA-256 校验 / 解压流程。
3. 解压完后：若没有 `config.yaml` 就从 `config.example.yaml` 复制一份。
4. `-AddToPath` 可把当前目录加入**用户级** `PATH`（新开的终端生效）。

### 参数

| 参数 | 说明 |
|---|---|
| `-Version <tag>` | 指定发布标签（缺省取最新） |
| `-Proxy <url>`   | GitHub 请求走代理 |
| `-Force`         | 即便 exe 已存在也重装 |
| `-AddToPath`     | 把安装目录加到用户 PATH |

### 示例

```powershell
cpa install                      # 装最新版
cpa install -Version v6.9.30     # 固定版本
cpa install -AddToPath           # 同时加入 PATH，之后任意目录可敲 cpa
cpa install -Force               # 覆盖式重装（保留已有 config.yaml）
```

安装完成后提示下一步：编辑 `config.yaml` → 登录（可选，跑原生
`./cli-proxy-api.exe -login` 等）→ `cpa start -Background`。

---

## `cpa uninstall`

### 行为

1. 列出将要删除 / 保留的文件，等待你输入 `YES` 确认（`-Yes` 跳过确认）。
2. 停止正在运行的实例。
3. 删除 Release 产物：`cli-proxy-api.exe` / `.exe.bak` / `config.example.yaml`
   / `LICENSE` / `README.md` / `README_CN.md` / `cli-proxy-api.log*` /
   `config.yaml.bak`。
4. **始终保留**：`cpa.ps1`、`cpa.cmd`、`SCRIPTS.md`。
5. **默认保留**：`config.yaml`、`auth-dir`、`backups/`——只有带 `-Purge`
   才会删除（可再用 `-KeepConfig` / `-KeepAuth` / `-KeepBackups` 细粒度保留）。

> **用户数据目录（`-KeepAuth` 覆盖的范围）**：
> `cpa` 会自动收集并一并处理以下目录——
> - `config.yaml` 里 `auth-dir:` 解析出的目录（默认 `~/.cli-proxy-api`）
> - `~/.cli-proxy-api`（默认位置）
> - `~/cliproxyapi`（早期版本留下的旧位置）
>
> 都是 OAuth tokens / 日志 / 本地缓存。`-Purge` 会全部删除，`-KeepAuth` 会
> 全部保留。

### 参数

| 参数 | 说明 |
|---|---|
| `-Purge`           | 连同 `config.yaml` / `auth-dir` / `backups/` 一起删（危险） |
| `-KeepConfig`      | 配合 `-Purge`：保留 `config.yaml` |
| `-KeepAuth`        | 配合 `-Purge`：保留 `auth-dir` |
| `-KeepBackups`     | 配合 `-Purge`：保留 `backups/` |
| `-RemoveFromPath`  | 从用户 PATH 里剔除当前目录（`cpa install -AddToPath` 的反操作） |
| `-Yes`             | 跳过确认提示 |

### 示例

```powershell
cpa uninstall                             # 只移除二进制 + 示例/日志；数据全保留
cpa uninstall -Yes                        # 同上，无需确认
cpa uninstall -Purge -KeepAuth            # 清除配置 + 备份，但保留 OAuth 凭据
cpa uninstall -Purge -RemoveFromPath -Yes # 全部清除并移出 PATH（只剩 cpa.ps1/cmd）
```

> 完全清理：最后关掉所有在本目录开着的终端，手动把整个安装目录删掉。
> `cpa.ps1` / `cpa.cmd` 作为管理脚本始终不会自删除。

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

最省事的办法是安装时直接让 `cpa` 帮你做：

**Windows**：

```powershell
.\cpa.cmd install -AddToPath
```

把 `cpa-manager` 所在目录写进**用户级** `PATH`（新开的终端生效）。手动做法：
在系统 → 环境变量里，把目录加到 `Path`。

**macOS / Linux**：

```bash
./cpa.sh install --add-to-path
```

在 `~/.local/bin/cpa` 或 `/usr/local/bin/cpa` 创建一个指向 `cpa.sh` 的软链。
如果 `~/.local/bin` 不在 `$PATH`，脚本会提示你加一行：

```bash
export PATH="$HOME/.local/bin:$PATH"   # ~/.bashrc 或 ~/.zshrc
```

要移除：

```powershell
# Windows
cpa uninstall -RemoveFromPath
```

```bash
# macOS / Linux
cpa uninstall --remove-from-path
# 或直接 rm ~/.local/bin/cpa
```

---

## 短参数（Prefix Matching）

所有子命令参数都支持**前缀匹配**：只要你写的短名在该子命令里**唯一匹配**
一个参数，就自动展开为完整名。以下是当前各子命令的可用短写：

| 子命令     | 短写   | 展开              |
|------------|--------|-------------------|
| install    | `-v`   | `-Version`        |
| install    | `-p`   | `-Proxy`          |
| install    | `-f`   | `-Force`          |
| install    | `-a`   | `-AddToPath`      |
| update     | `-v`   | `-Version`        |
| update     | `-f`   | `-Force`          |
| update     | `-r`   | `-Restart`        |
| update     | `-n`   | `-NoStop`         |
| update     | `-p`   | `-Proxy`          |
| update     | `-k`   | `-KeepArchive`    |
| update     | `-sk`  | `-SkipConfigSync` |
| uninstall  | `-p`   | `-Purge`          |
| uninstall  | `-kc`  | `-KeepConfig`     |
| uninstall  | `-ka`  | `-KeepAuth`       |
| uninstall  | `-kb`  | `-KeepBackups`    |
| uninstall  | `-r`   | `-RemoveFromPath` |
| uninstall  | `-y`   | `-Yes`            |
| version    | `-t`   | `-Tag`            |
| version    | `-p`   | `-Proxy`          |
| start      | `-b`   | `-Background`     |
| start      | `-t`   | `-Tui`            |
| start      | `-s`   | `-Standalone`     |
| start      | `-c`   | `-Config`         |
| start      | `-l`   | `-LogFile`        |
| start      | `-e`   | `-ExtraArgs`      |
| start      | `-f`   | `-Force`          |
| restart    | `-b`   | `-Background`     |
| backup     | `-n`   | `-Name`           |
| backup     | `-d`   | `-Dir`            |
| backup     | `-l`   | `-List`           |
| backup     | `-r`   | `-Restore`        |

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
