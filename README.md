# cpa-manager

跨平台的 [CLIProxyAPI](https://github.com/router-for-me/CLIProxyAPI) 管理脚本。

它负责安装、更新、启动、停止、查看状态、备份和卸载 CLIProxyAPI。仓库只放管理脚本，CLIProxyAPI 的二进制、配置、日志和备份都会被 `.gitignore` 过滤。

| 平台 | 入口 | 依赖 |
|---|---|---|
| Windows | `cpa.cmd` / `cpa.ps1` | PowerShell 5+ |
| macOS / Linux / FreeBSD | `cpa.sh` | `bash`、`curl`、`tar` |

## 安装

### 全新安装

把 CLIProxyAPI 安装到 `cpa-manager` 目录本身，适合第一次部署。

**Windows**

```powershell
git clone https://github.com/LiLittleCat/cpa-manager.git
cd cpa-manager
.\cpa.cmd install -AddToPath
```

**macOS / Linux / FreeBSD**

```bash
git clone https://github.com/LiLittleCat/cpa-manager.git
cd cpa-manager
chmod +x cpa.sh
./cpa.sh install --add-to-path
```

安装会自动下载匹配当前系统和架构的 CLIProxyAPI Release，校验 SHA-256，解压到当前目录，并从 `config.example.yaml` 生成 `config.yaml`。

### 接管已有安装

把 `cpa-manager` 放到已有 CLIProxyAPI 目录下面，`cpa` 会自动管理父目录里的二进制和配置：

```text
cliproxy/
├── cli-proxy-api(.exe)
├── config.yaml
└── cpa-manager/
```

也可以用 `CPA_INSTALL_DIR` 指向已有安装目录：

```powershell
$env:CPA_INSTALL_DIR = 'D:\apps\cliproxy'
cpa status
```

```bash
export CPA_INSTALL_DIR=/opt/cliproxy
cpa status
```

`cpa` 会按顺序寻找 CLIProxyAPI 安装目录：

1. `CPA_INSTALL_DIR`
2. 脚本所在目录
3. 脚本所在目录的父目录
4. 脚本所在目录作为新安装目录

## 使用

### 启动

编辑配置后启动服务：

```powershell
cpa status
notepad .\config.yaml
.\cli-proxy-api.exe -login
cpa start -Background
```

macOS / Linux / FreeBSD 对应命令：

```bash
cpa status
$EDITOR ./config.yaml
./cli-proxy-api -login
cpa start --background
```

OAuth 登录仍使用 CLIProxyAPI 原生命令，例如 `-login`、`-claude-login`、`-codex-login`、`-codex-device-login`。

### 常用命令

| 子命令 | 用途 | Windows 参数 | macOS / Linux / FreeBSD 参数 |
|---|---|---|---|
| `cpa install` | 首次安装 CLIProxyAPI | `-Version <tag>` `-Proxy <url>` `-Force` `-AddToPath` | `--version <tag>` `--proxy <url>` `--force` `--add-to-path` |
| `cpa update` | 更新 Release，校验 SHA-256，同步配置差异 | `-Version <tag>` `-Force` `-Restart` `-NoStop` `-Proxy <url>` `-KeepArchive` `-SkipConfigSync` | `--version <tag>` `--force` `--restart` `--no-stop` `--proxy <url>` `--keep-archive` `--skip-config-sync` |
| `cpa uninstall` | 卸载 Release 文件，默认保留用户数据 | `-Purge` `-KeepConfig` `-KeepAuth` `-KeepBackups` `-RemoveFromPath` `-Yes` | `--purge` `--keep-config` `--keep-auth` `--keep-backups` `--remove-from-path` `--yes` |
| `cpa start` | 启动服务，支持前台、后台、TUI | `-Background` `-Tui` `-Standalone` `-Config <path>` `-LogFile <path>` `-ExtraArgs <args...>` `-Force` | `--background` `--tui` `--standalone` `--config <path>` `--log-file <path>` `--force`，其余参数透传给 `cli-proxy-api` |
| `cpa stop` | 停止服务 | 无 | 无 |
| `cpa restart` | 重启服务 | `-Background` | `--background` |
| `cpa status` | 查看安装目录、版本、PID、端口 | 无 | 无 |
| `cpa version` | 对比本地版本和远端 Release | `-Tag <release>` `-Proxy <url>` | `--tag <release>` `--proxy <url>` |
| `cpa backup` | 备份或恢复 `config.yaml` 和 OAuth 数据 | `-Name <tag>` `-Dir <path>` `-List` `-Restore <file>` | `--name <tag>` `--dir <path>` `--list` `--restore <file>` |
| `cpa help` | 查看完整帮助 | 无 | 无 |

Shell 版本使用长参数时改成 `--kebab-case`：

```bash
cpa update --restart
cpa start --background
cpa backup --list
```

### 数据和卸载

默认保留这些用户数据：

- `config.yaml`
- `auth-dir`，通常是 `~/.cli-proxy-api`
- `backups/`

卸载 Release 文件：

```powershell
cpa uninstall
```

清理用户数据和 PATH：

```powershell
cpa uninstall -Purge -RemoveFromPath -Yes
```

```bash
cpa uninstall --purge --remove-from-path --yes
```

### 备份

备份会打包 `config.yaml` 和 `auth-dir`：

```powershell
cpa backup
cpa backup -Name pre-v7
cpa backup -List
cpa backup -Restore cpa-20260424-120000-pre-v7.zip
```

Shell 版本生成 `.tar.gz` 备份：

```bash
cpa backup --name pre-v7
cpa backup --list
cpa backup --restore cpa-20260424-120000-pre-v7.tar.gz
```

恢复前先停止服务：

```powershell
cpa stop
cpa backup -Restore <file>
```

常用短写：`-v` version/tag、`-f` force、`-r` restart/restore/remove、`-b` background、`-l` list/log-file、`-n` name/no-stop。

完整帮助：

```powershell
cpa help
```
