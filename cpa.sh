#!/usr/bin/env bash
# cpa - CLIProxyAPI controller for macOS / Linux.
#
# Subcommands: install update uninstall start stop restart status version
#              backup help (no args -> interactive menu)
#
# Counterpart of cpa.ps1. Intentionally single-file: drop cpa.sh + README.md
# anywhere, chmod +x, run it. See README.md for the full walkthrough.

set -euo pipefail

# ---------------------------------------------------------------------------
# Constants / path resolution
# ---------------------------------------------------------------------------
REPO='router-for-me/CLIProxyAPI'
EXE_NAME='cli-proxy-api'
CONFIG_NAME='config.yaml'

# SCRIPT_DIR = dir containing this script (follows symlinks).
_src="${BASH_SOURCE[0]}"
while [ -L "$_src" ]; do
    _dir="$(cd -P "$(dirname "$_src")" && pwd)"
    _src="$(readlink "$_src")"
    [[ "$_src" != /* ]] && _src="$_dir/$_src"
done
SCRIPT_DIR="$(cd -P "$(dirname "$_src")" && pwd)"

# Resolve $INSTALL_DIR: where cli-proxy-api (binary) lives / should live.
#   1. $CPA_INSTALL_DIR
#   2. script dir (if it contains exe / config / config.example)
#   3. parent dir (same marker check)  -- layout: <install>/cpa-manager/cpa.sh
#   4. fallback: script dir
resolve_install_dir() {
    if [ -n "${CPA_INSTALL_DIR:-}" ] && [ -d "$CPA_INSTALL_DIR" ]; then
        ( cd "$CPA_INSTALL_DIR" && pwd ); return
    fi
    local here="$SCRIPT_DIR"
    local markers=("$EXE_NAME" 'config.yaml' 'config.example.yaml')
    local m
    for m in "${markers[@]}"; do
        [ -e "$here/$m" ] && { echo "$here"; return; }
    done
    local parent; parent="$(cd "$here/.." && pwd)"
    if [ -n "$parent" ] && [ "$parent" != "$here" ]; then
        for m in "${markers[@]}"; do
            [ -e "$parent/$m" ] && { echo "$parent"; return; }
        done
    fi
    echo "$here"
}
INSTALL_DIR="$(resolve_install_dir)"
EXE_PATH="$INSTALL_DIR/$EXE_NAME"
CONFIG_PATH="$INSTALL_DIR/$CONFIG_NAME"
DEFAULT_LOG="$INSTALL_DIR/cli-proxy-api.log"
PID_FILE="$INSTALL_DIR/cli-proxy-api.pid"

# ---------------------------------------------------------------------------
# Pretty output + tool helpers
# ---------------------------------------------------------------------------
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
    C_CYAN='\033[36m'; C_GREEN='\033[32m'; C_YELLOW='\033[33m'; C_RED='\033[31m'; C_OFF='\033[0m'
else
    C_CYAN=''; C_GREEN=''; C_YELLOW=''; C_RED=''; C_OFF=''
fi
log_info() { printf '%b[cpa ]%b %s\n' "$C_CYAN"   "$C_OFF" "$*"; }
log_ok()   { printf '%b[ ok ]%b %s\n' "$C_GREEN"  "$C_OFF" "$*"; }
log_warn() { printf '%b[warn]%b %s\n' "$C_YELLOW" "$C_OFF" "$*"; }
log_err()  { printf '%b[fail]%b %s\n' "$C_RED"    "$C_OFF" "$*" >&2; }
die() { log_err "$*"; exit 1; }

need() { command -v "$1" >/dev/null 2>&1 || die "required tool not found: $1"; }

# sha256sum (Linux) / shasum -a 256 (macOS)
sha256() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{print $1}'
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$1" | awk '{print $1}'
    else
        die "need sha256sum or shasum"
    fi
}

# http GET; respects $HTTPS_PROXY / --proxy, follows redirects, fails hard.
http_get() {
    local url="$1" out="${2:-}" proxy="${3:-}"
    local args=(-fsSL --retry 2 -A 'CLIProxyAPI-CPA')
    [ -n "$proxy" ] && args+=(--proxy "$proxy")
    if [ -n "$out" ]; then
        curl "${args[@]}" "$url" -o "$out"
    else
        curl "${args[@]}" "$url"
    fi
}

# Resolve a release tag without hitting the GitHub API:
#   - specific version: just normalise it (no network call)
#   - latest: follow the /releases/latest redirect, extract tag from final URL
# Prints the tag (e.g. "v1.2.3") on success; returns 1 on failure.
get_release_tag_direct() {
    local version="${1:-}" proxy="${2:-}"
    if [ -n "$version" ]; then
        normalize_tag "$version"; return 0
    fi
    local args=(-fsSL --retry 2 -A 'CLIProxyAPI-CPA' -o /dev/null -w '%{url_effective}')
    [ -n "$proxy" ] && args+=(--proxy "$proxy")
    local final_url tag
    final_url="$(curl "${args[@]}" "https://github.com/$REPO/releases/latest" 2>/dev/null || true)"
    tag="$(printf '%s' "$final_url" | grep -Eo 'releases/tag/[^/?#[:space:]]+' | sed 's|releases/tag/||' | head -n1)"
    [ -n "$tag" ] && { echo "$tag"; return 0; }
    return 1
}

# GitHub API GET: adds Authorization + Accept headers; uses GH_TOKEN / GITHUB_TOKEN when set.
github_api_get() {
    local url="$1" out="${2:-}" proxy="${3:-}"
    local args=(-fsSL --retry 2 -A 'CLIProxyAPI-CPA'
        -H 'Accept: application/vnd.github+json'
        -H 'X-GitHub-Api-Version: 2022-11-28')
    local token="${GH_TOKEN:-${GITHUB_TOKEN:-}}"
    [ -n "$token" ] && args+=(-H "Authorization: Bearer $token")
    [ -n "$proxy" ] && args+=(--proxy "$proxy")
    if [ -n "$out" ]; then
        curl "${args[@]}" "$url" -o "$out"
    else
        curl "${args[@]}" "$url"
    fi
}

# Map `uname -s` / `uname -m` to the release-asset naming convention.
# Supported matrix (see README):
#   Darwin  + x86_64|arm64   -> darwin_{amd64,arm64}.tar.gz
#   Linux   + x86_64|aarch64 -> linux_{amd64,arm64}.tar.gz
#   FreeBSD + x86_64|aarch64 -> freebsd_{amd64,arm64}.tar.gz
# Windows is handled by cpa.ps1 (windows_{amd64,arm64}.zip).
detect_os() {
    case "$(uname -s)" in
        Darwin)  echo darwin ;;
        Linux)   echo linux ;;
        FreeBSD) echo freebsd ;;
        *) die "unsupported OS: $(uname -s) (supported: Darwin / Linux / FreeBSD; Windows use cpa.ps1)";;
    esac
}
detect_arch() {
    case "$(uname -m)" in
        x86_64|amd64)   echo amd64 ;;
        aarch64|arm64)  echo arm64 ;;
        *) die "unsupported arch: $(uname -m) (supported: amd64 / arm64)";;
    esac
}

get_installed_version() {
    [ -x "$EXE_PATH" ] || return 1
    local out; out="$("$EXE_PATH" --version 2>/dev/null || true)"
    local ver; ver="$(printf '%s\n' "$out" | grep -Eo 'Version:[[:space:]]*[0-9]+\.[0-9]+\.[0-9]+' | head -n1 | awk '{print $NF}')"
    [ -n "$ver" ] && { echo "$ver"; return 0; }
    return 1
}

normalize_tag() { case "$1" in v*) echo "$1";; *) echo "v$1";; esac; }

# Extract value from config.yaml:  key: value
yaml_scalar() {
    local key="$1" file="${2:-$CONFIG_PATH}"
    [ -f "$file" ] || return 1
    awk -v k="$key" '
        $0 ~ "^[[:space:]]*"k":" {
            sub("^[[:space:]]*"k":[[:space:]]*", "")
            sub("[[:space:]]*#.*$", "")
            gsub(/^[\047"]|[\047"][[:space:]]*$/, "")
            print; exit
        }' "$file"
}

# Primary auth-dir + legacy candidates
resolve_auth_dir() {
    local raw
    raw="$(yaml_scalar auth-dir 2>/dev/null || true)"
    [ -z "$raw" ] && raw="~/.cli-proxy-api"
    # shellcheck disable=SC2088
    case "$raw" in "~"*) raw="${HOME}${raw#\~}";; esac
    # realpath if possible, else leave as-is
    if command -v realpath >/dev/null 2>&1; then
        realpath -m "$raw" 2>/dev/null || echo "$raw"
    else
        echo "$raw"
    fi
}
user_data_dirs() {
    local primary; primary="$(resolve_auth_dir)"
    local -a cands=("$primary" "$HOME/.cli-proxy-api" "$HOME/cliproxyapi")
    local seen=""  d
    for d in "${cands[@]}"; do
        [ -d "$d" ] || continue
        case ":$seen:" in *":$d:"*) continue;; esac
        seen="$seen:$d"
        printf '%s\n' "$d"
    done
}

running_pid() {
    local pid=''
    if [ -f "$PID_FILE" ]; then
        pid="$(cat "$PID_FILE" 2>/dev/null || true)"
        if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
            echo "$pid"; return 0
        fi
    fi
    # Fallback: search by binary path
    if command -v pgrep >/dev/null 2>&1; then
        pid="$(pgrep -f "$EXE_PATH" 2>/dev/null | head -n1 || true)"
        [ -n "$pid" ] && { echo "$pid"; return 0; }
    fi
    return 1
}

config_port_scheme() {
    local port tls scheme
    port="$(yaml_scalar port 2>/dev/null || true)"
    tls='http'
    if [ -f "$CONFIG_PATH" ] && awk '/^tls:/{f=1;next} f && /^[^[:space:]]/{exit} f && /enable:[[:space:]]*true/{print "1"; exit}' "$CONFIG_PATH" | grep -q 1; then
        tls='https'
    fi
    scheme="$tls"
    echo "$scheme $port"
}

# ---------------------------------------------------------------------------
# Subcommand: update
# ---------------------------------------------------------------------------
cmd_update() {
    local version='' force=0 restart=0 nostop=0 proxy='' keep_archive=0 skip_sync=0
    while [ $# -gt 0 ]; do
        case "$1" in
            -v|--version) version="$2"; shift 2;;
            -f|--force) force=1; shift;;
            -r|--restart) restart=1; shift;;
            -n|--no-stop) nostop=1; shift;;
            -p|--proxy) proxy="$2"; shift 2;;
            --keep-archive) keep_archive=1; shift;;
            --skip-config-sync) skip_sync=1; shift;;
            *) die "update: unknown arg: $1";;
        esac
    done
    need curl; need tar
    local os arch; os="$(detect_os)"; arch="$(detect_arch)"
    log_info "Platform: ${os}_${arch}"

    log_info "Resolving release tag ..."
    local target_tag target_ver asset_name asset_url sum_url
    # Try direct (no API): follow /releases/latest redirect to extract the tag.
    if target_tag="$(get_release_tag_direct "$version" "$proxy")"; then
        log_info "Tag resolved via redirect (no API)"
    else
        # Fallback: GitHub API
        log_info "Redirect method failed, trying GitHub API ..."
        local api_url
        if [ -n "$version" ]; then
            api_url="https://api.github.com/repos/$REPO/releases/tags/$(normalize_tag "$version")"
        else
            api_url="https://api.github.com/repos/$REPO/releases/latest"
        fi
        local meta; meta="$(github_api_get "$api_url" '' "$proxy")" || \
            die "GitHub API failed (HTTP 403 = rate limit or auth; set GH_TOKEN=<token> to authenticate)"
        target_tag="$(printf '%s' "$meta" | grep -Eo '"tag_name":[[:space:]]*"[^"]+"' | head -n1 | sed -E 's/.*"([^"]+)"$/\1/')"
        [ -n "$target_tag" ] || die "could not parse tag_name from API response"
    fi
    target_ver="${target_tag#v}"
    asset_name="CLIProxyAPI_${target_ver}_${os}_${arch}.tar.gz"
    asset_url="https://github.com/$REPO/releases/download/$target_tag/$asset_name"
    sum_url="https://github.com/$REPO/releases/download/$target_tag/checksums.txt"

    log_info "Target release : $target_tag"
    log_info "Asset          : $asset_name"

    local installed=''; installed="$(get_installed_version || true)"
    if [ -n "$installed" ]; then log_info "Installed      : v$installed"; else log_info "Installed      : (not detected)"; fi
    if [ -n "$installed" ] && [ "$installed" = "$target_ver" ] && [ $force -eq 0 ]; then
        log_ok "Already on $target_tag. Use --force to reinstall."; return 0
    fi

    local tmp; tmp="$(mktemp -d -t cliproxyapi.XXXXXX)"
    trap 'trap - RETURN; [ "${keep_archive:-0}" -eq 0 ] && rm -rf "$tmp"' RETURN
    local tar_path="$tmp/$asset_name" sums_path="$tmp/checksums.txt"

    log_info "Downloading checksums ..."; http_get "$sum_url"   "$sums_path" "$proxy"
    log_info "Downloading $asset_name ..."; http_get "$asset_url" "$tar_path"  "$proxy"

    local expected actual
    expected="$(awk -v n="$asset_name" '$2==n || $2=="*"n {print $1; exit}' "$sums_path")"
    [ -n "$expected" ] || die "could not find $asset_name in checksums.txt"
    actual="$(sha256 "$tar_path")"
    [ "$actual" = "$expected" ] || die "SHA-256 mismatch: expected $expected got $actual"
    log_ok "SHA-256 verified ($actual)"

    local stage="$tmp/extracted"; mkdir -p "$stage"
    tar -xzf "$tar_path" -C "$stage"
    local new_exe
    new_exe="$(find "$stage" -type f -name "$EXE_NAME" | head -n1)"
    [ -n "$new_exe" ] || die "archive does not contain $EXE_NAME"
    local stage_root; stage_root="$(dirname "$new_exe")"

    local was_running=0 pid=''
    if pid="$(running_pid)"; then
        if [ $nostop -eq 1 ]; then die "cli-proxy-api is running (PID $pid). Stop it or omit --no-stop."; fi
        was_running=1
        log_info "Stopping running cli-proxy-api (PID $pid)"
        kill "$pid" 2>/dev/null || true
        for _ in $(seq 1 20); do sleep 0.2; kill -0 "$pid" 2>/dev/null || break; done
        kill -0 "$pid" 2>/dev/null && kill -9 "$pid" 2>/dev/null || true
        rm -f "$PID_FILE"
    fi

    local backup_exe="${EXE_PATH}.bak"
    if [ -f "$EXE_PATH" ]; then
        log_info "Backing up old binary -> $(basename "$backup_exe")"
        cp -f "$EXE_PATH" "$backup_exe"
    fi

    local old_example="$INSTALL_DIR/config.example.yaml"
    local old_example_backup="$tmp/config.example.old"
    [ -f "$old_example" ] && cp "$old_example" "$old_example_backup" || true

    log_info "Installing files to $INSTALL_DIR"
    (
        cd "$stage_root"
        # copy everything except config.yaml / docs that belong to the user's repo
        find . -type f ! -name "$CONFIG_NAME" ! -name 'README.md' ! -name 'README_CN.md' ! -name 'LICENSE' -print0 | while IFS= read -r -d '' f; do
            rel="${f#./}"
            dest="$INSTALL_DIR/$rel"
            mkdir -p "$(dirname "$dest")"
            cp -f "$f" "$dest"
        done
    ) || { log_err "Install failed"; [ -f "$backup_exe" ] && cp -f "$backup_exe" "$EXE_PATH"; exit 1; }
    chmod +x "$EXE_PATH" 2>/dev/null || true

    local new_ver; new_ver="$(get_installed_version || true)"
    [ -n "$new_ver" ] && log_ok "Updated to v$new_ver" || log_warn "Updated, but could not read new version."

    if [ $skip_sync -eq 0 ] && [ -f "$old_example_backup" ] && [ -f "$old_example" ] && [ -f "$CONFIG_PATH" ]; then
        log_info "config.example.yaml diff (old vs new):"
        if diff -u "$old_example_backup" "$old_example" | grep -E '^[+-]' | grep -vE '^(\+\+\+|---)' >/dev/null; then
            diff -u "$old_example_backup" "$old_example" | sed -n '/^[+-]/{/^[+]\{3\}\|^[-]\{3\}/!p}' | sed 's/^/    /'
            log_warn "Review the diff above and manually merge any new keys into $CONFIG_PATH."
            log_warn "(Shell edition only prints the diff; the PowerShell edition auto-merges.)"
        else
            log_ok "config.example.yaml unchanged."
        fi
    fi

    if [ $was_running -eq 1 ] && [ $restart -eq 1 ]; then
        log_info "Restarting cli-proxy-api ..."
        cmd_start --background
    elif [ $was_running -eq 1 ]; then
        log_warn "Service was stopped. Run 'cpa start --background' to restart."
    fi
}

# ---------------------------------------------------------------------------
# Subcommand: install / uninstall
# ---------------------------------------------------------------------------
cmd_install() {
    local version='' proxy='' force=0 add_to_path=0
    while [ $# -gt 0 ]; do
        case "$1" in
            -v|--version) version="$2"; shift 2;;
            -p|--proxy)   proxy="$2"; shift 2;;
            -f|--force)   force=1; shift;;
            -a|--add-to-path) add_to_path=1; shift;;
            *) die "install: unknown arg: $1";;
        esac
    done
    if [ -f "$EXE_PATH" ] && [ $force -eq 0 ]; then
        local v; v="$(get_installed_version || echo '?')"
        die "cli-proxy-api already exists (v$v). Use 'cpa update' or 'cpa install --force'."
    fi
    local upd_args=(--force --skip-config-sync)
    [ -n "$version" ] && upd_args+=(--version "$version")
    [ -n "$proxy"   ] && upd_args+=(--proxy "$proxy")
    cmd_update "${upd_args[@]}"

    local example="$INSTALL_DIR/config.example.yaml"
    if [ ! -f "$CONFIG_PATH" ] && [ -f "$example" ]; then
        cp -f "$example" "$CONFIG_PATH"
        log_ok "Created $CONFIG_NAME from config.example.yaml"
        log_warn "Review $CONFIG_PATH (port, auth-dir, API keys) before starting."
    elif [ -f "$CONFIG_PATH" ]; then
        log_info "Existing $CONFIG_NAME preserved."
    fi

    if [ $add_to_path -eq 1 ]; then
        install_symlink
    fi
    log_ok "Install complete. Next steps:"
    echo "    1. Edit $CONFIG_PATH"
    echo "    2. (Optional) Authenticate: $EXE_PATH -login  (or -claude-login / -codex-login ...)"
    echo "    3. cpa start --background"
}

# install a `cpa` symlink into ~/.local/bin (preferred) or /usr/local/bin
install_symlink() {
    local target_dir=''  link
    for cand in "$HOME/.local/bin" "/usr/local/bin"; do
        if [ -d "$cand" ] && [ -w "$cand" ]; then target_dir="$cand"; break; fi
    done
    if [ -z "$target_dir" ]; then
        mkdir -p "$HOME/.local/bin" && target_dir="$HOME/.local/bin" || die "no writable bin dir"
    fi
    link="$target_dir/cpa"
    ln -sf "$SCRIPT_DIR/cpa.sh" "$link"
    chmod +x "$SCRIPT_DIR/cpa.sh"
    log_ok "Symlinked $link -> $SCRIPT_DIR/cpa.sh"
    case ":$PATH:" in
        *":$target_dir:"*) : ;;
        *) log_warn "$target_dir is not in \$PATH. Add this to your shell rc:";
           echo "    export PATH=\"$target_dir:\$PATH\"";;
    esac
}

cmd_uninstall() {
    local purge=0 keep_config=0 keep_auth=0 keep_backups=0 remove_path=0 yes=0
    while [ $# -gt 0 ]; do
        case "$1" in
            -p|--purge) purge=1; shift;;
            --keep-config) keep_config=1; shift;;
            --keep-auth)   keep_auth=1; shift;;
            --keep-backups) keep_backups=1; shift;;
            -r|--remove-from-path) remove_path=1; shift;;
            -y|--yes) yes=1; shift;;
            *) die "uninstall: unknown arg: $1";;
        esac
    done
    local rm_config=0 rm_auth=0 rm_backups=0
    [ $purge -eq 1 ] && [ $keep_config  -eq 0 ] && rm_config=1
    [ $purge -eq 1 ] && [ $keep_auth    -eq 0 ] && rm_auth=1
    [ $purge -eq 1 ] && [ $keep_backups -eq 0 ] && rm_backups=1

    local release_files=(
        "$EXE_NAME" "$EXE_NAME.bak"
        'config.example.yaml' 'LICENSE' 'README.md' 'README_CN.md'
        'config.yaml.bak' 'cli-proxy-api.log' 'cli-proxy-api.log.1' 'cli-proxy-api.log.err'
        'cli-proxy-api.pid'
    )
    local backups_dir="$INSTALL_DIR/backups"
    local -a data_dirs=(); while IFS= read -r d; do data_dirs+=("$d"); done < <(user_data_dirs)

    log_warn "cpa uninstall - about to remove:"
    local f
    for f in "${release_files[@]}"; do
        [ -e "$INSTALL_DIR/$f" ] && echo "    - $INSTALL_DIR/$f"
    done
    [ $rm_config  -eq 1 ] && [ -f "$CONFIG_PATH"  ] && echo "    - $CONFIG_PATH (user config)"
    if [ $rm_auth -eq 1 ]; then
        for d in "${data_dirs[@]}"; do echo "    - $d (OAuth tokens / logs)"; done
    fi
    [ $rm_backups -eq 1 ] && [ -d "$backups_dir" ] && echo "    - $backups_dir (all backups)"
    log_info "Kept:"
    [ $rm_config  -eq 0 ] && echo "    + $CONFIG_PATH"
    if [ $rm_auth -eq 0 ]; then for d in "${data_dirs[@]}"; do echo "    + $d"; done; fi
    [ $rm_backups -eq 0 ] && echo "    + $backups_dir"
    echo "    + $SCRIPT_DIR  (management scripts: cpa.sh / cpa.ps1 / README.md)"

    if [ $yes -eq 0 ]; then
        read -r -p 'Type YES to proceed: ' ans
        [ "$ans" = 'YES' ] || { log_info 'Aborted.'; return 0; }
    fi

    local pid; if pid="$(running_pid)"; then
        log_info "Stopping cli-proxy-api (PID $pid)"
        kill "$pid" 2>/dev/null || true; sleep 0.4
        kill -0 "$pid" 2>/dev/null && kill -9 "$pid" 2>/dev/null || true
        rm -f "$PID_FILE"
    fi

    local errs=()
    for f in "${release_files[@]}"; do
        [ -e "$INSTALL_DIR/$f" ] || continue
        rm -f "$INSTALL_DIR/$f" && log_ok "removed $f" || errs+=("$f")
    done
    if [ $rm_config -eq 1 ] && [ -f "$CONFIG_PATH" ]; then
        rm -f "$CONFIG_PATH" && log_ok "removed $CONFIG_NAME" || errs+=("$CONFIG_NAME")
    fi
    if [ $rm_auth -eq 1 ]; then
        for d in "${data_dirs[@]}"; do
            [ -d "$d" ] || continue
            rm -rf "$d" && log_ok "removed $d" || errs+=("$d")
        done
    fi
    if [ $rm_backups -eq 1 ] && [ -d "$backups_dir" ]; then
        rm -rf "$backups_dir" && log_ok "removed backups/" || errs+=("backups")
    fi

    if [ $remove_path -eq 1 ]; then
        local link
        for cand in "$HOME/.local/bin/cpa" "/usr/local/bin/cpa"; do
            if [ -L "$cand" ] && [ "$(readlink "$cand")" = "$SCRIPT_DIR/cpa.sh" ]; then
                rm -f "$cand" && log_ok "removed symlink $cand"
            fi
        done
    fi

    if [ ${#errs[@]} -gt 0 ]; then
        log_warn "Completed with errors:"; printf '    ! %s\n' "${errs[@]}"
    else
        log_ok "Uninstall complete."
    fi
    log_info "To remove this folder entirely, close terminals using it and delete: $INSTALL_DIR"
}

# ---------------------------------------------------------------------------
# Subcommand: start / stop / restart / status
# ---------------------------------------------------------------------------
cmd_start() {
    local background=0 tui=0 standalone=0 cfg='' logfile='' force=0
    local extra_args=()
    while [ $# -gt 0 ]; do
        case "$1" in
            -b|--background) background=1; shift;;
            -t|--tui) tui=1; shift;;
            -s|--standalone) standalone=1; shift;;
            -c|--config) cfg="$2"; shift 2;;
            -l|--log-file) logfile="$2"; shift 2;;
            -f|--force) force=1; shift;;
            --) shift; extra_args+=("$@"); break;;
            *) extra_args+=("$1"); shift;;
        esac
    done
    [ -x "$EXE_PATH" ] || die "cli-proxy-api not found / not executable: $EXE_PATH"
    [ -z "$cfg" ] && cfg="$CONFIG_PATH"
    [ -z "$logfile" ] && logfile="$DEFAULT_LOG"
    [ -f "$cfg" ] || die "config file not found: $cfg"

    local pid; if pid="$(running_pid)"; then
        if [ $force -eq 1 ]; then
            log_info "Stopping running instance (PID $pid)"
            kill "$pid" 2>/dev/null || true; sleep 0.5
            kill -0 "$pid" 2>/dev/null && kill -9 "$pid" 2>/dev/null || true
            rm -f "$PID_FILE"
        else
            log_warn "cli-proxy-api already running (PID $pid). Use --force to replace."; return 0
        fi
    fi

    local args=(-config "$cfg")
    [ $tui -eq 1 ] && args+=(-tui)
    [ $standalone -eq 1 ] && args+=(-standalone)
    [ ${#extra_args[@]} -gt 0 ] && args+=("${extra_args[@]}")

    local sp; sp=($(config_port_scheme))
    local scheme="${sp[0]:-http}" port="${sp[1]:-}"

    if [ $background -eq 1 ]; then
        [ $tui -eq 1 ] && die "--tui cannot be combined with --background (TUI needs a console)."
        [ -f "$logfile"    ] && mv -f "$logfile" "$logfile.1" 2>/dev/null || true
        local errlog="$logfile.err"
        : > "$errlog"
        log_info "Launching in background ..."
        log_info "  exe  : $EXE_PATH"
        log_info "  args : ${args[*]}"
        log_info "  log  : $logfile"
        ( cd "$INSTALL_DIR" && nohup "$EXE_PATH" "${args[@]}" >"$logfile" 2>"$errlog" & echo $! >"$PID_FILE" )
        sleep 0.7
        local new_pid; new_pid="$(cat "$PID_FILE" 2>/dev/null || true)"
        if [ -z "$new_pid" ] || ! kill -0 "$new_pid" 2>/dev/null; then
            log_warn "Process exited immediately. See: $logfile / $errlog"
            [ -f "$errlog" ] && tail -n 30 "$errlog"
            return 1
        fi
        log_ok "Started (PID $new_pid)"
        [ -n "$port" ] && log_info "Listening on $scheme://localhost:$port"
        log_info "Stop with: cpa stop"
    else
        log_info "Launching in foreground ... (Ctrl+C to stop)"
        log_info "  args : ${args[*]}"
        [ -n "$port" ] && [ $tui -eq 0 ] && log_info "Listening on $scheme://localhost:$port"
        cd "$INSTALL_DIR" && exec "$EXE_PATH" "${args[@]}"
    fi
}

cmd_stop() {
    local pid; if ! pid="$(running_pid)"; then log_info "cli-proxy-api is not running."; return 0; fi
    log_info "Stopping PID $pid"
    kill "$pid" 2>/dev/null || true
    for _ in $(seq 1 15); do sleep 0.2; kill -0 "$pid" 2>/dev/null || { rm -f "$PID_FILE"; log_ok "Stopped."; return 0; }; done
    kill -9 "$pid" 2>/dev/null && rm -f "$PID_FILE" && log_ok "Stopped (SIGKILL)." || log_err "Failed to stop PID $pid"
}

cmd_restart() {
    local bg=0
    while [ $# -gt 0 ]; do case "$1" in -b|--background) bg=1; shift;; *) die "restart: unknown arg: $1";; esac; done
    cmd_stop
    if [ $bg -eq 1 ]; then cmd_start --background; else cmd_start; fi
}

cmd_status() {
    log_info "InstallDir : $INSTALL_DIR"
    if [ -n "${CPA_INSTALL_DIR:-}" ]; then log_info "  (from \$CPA_INSTALL_DIR)"
    elif [ "$INSTALL_DIR" = "$SCRIPT_DIR" ]; then log_info "  (cpa-manager folder itself)"
    else log_info "  (auto-detected parent of cpa-manager)"; fi
    local v; if v="$(get_installed_version)"; then log_info "Version    : v$v"; else log_warn "Version    : (not installed, run: cpa install)"; fi
    local sp; sp=($(config_port_scheme))
    local pid
    if pid="$(running_pid)"; then
        local addr=''
        [ -n "${sp[1]:-}" ] && addr="${sp[0]}://localhost:${sp[1]}"
        log_ok "Running : PID $pid  -> ${addr:-(port unknown)}"
    else
        log_warn "Running : no"
    fi
}

# ---------------------------------------------------------------------------
# Subcommand: version
# ---------------------------------------------------------------------------
cmd_version() {
    local tag='' proxy=''
    while [ $# -gt 0 ]; do
        case "$1" in
            -t|--tag) tag="$2"; shift 2;;
            -p|--proxy) proxy="$2"; shift 2;;
            *) die "version: unknown arg: $1";;
        esac
    done
    local local_ver=''; local_ver="$(get_installed_version || true)"
    if [ -n "$local_ver" ]; then log_info "Installed : v$local_ver"; else log_warn "Installed : (not detected)"; fi

    local api_url
    if [ -n "$tag" ]; then api_url="https://api.github.com/repos/$REPO/releases/tags/$(normalize_tag "$tag")"
    else                   api_url="https://api.github.com/repos/$REPO/releases/latest"; fi

    if [ -n "$tag" ]; then log_info "Fetching release $(normalize_tag "$tag") from GitHub ..."
    else                   log_info "Fetching latest release from GitHub ..."; fi
    local meta; meta="$(github_api_get "$api_url" '' "$proxy" 2>/dev/null)" || { log_warn "Could not reach GitHub (set GH_TOKEN=<token> if rate-limited)."; return 1; }
    local remote_tag published
    remote_tag="$(printf '%s' "$meta" | grep -Eo '"tag_name":[[:space:]]*"[^"]+"' | head -n1 | sed -E 's/.*"([^"]+)"$/\1/')"
    published="$(printf '%s' "$meta" | grep -Eo '"published_at":[[:space:]]*"[^"]+"' | head -n1 | sed -E 's/.*"([^"]+)"$/\1/')"
    log_info "Remote    : $remote_tag  (published $published)"
    local remote_ver="${remote_tag#v}"

    if [ -z "$local_ver" ]; then log_warn "No local install. Run 'cpa update' to install $remote_tag."; return 0; fi
    if [ "$local_ver" = "$remote_ver" ]; then
        if [ -n "$tag" ]; then log_ok "Matches pinned release."; else log_ok "Up to date."; fi
    elif [ -n "$tag" ]; then
        log_warn "Differs from pinned release: v$local_ver vs $remote_tag"
    else
        log_warn "Update available: v$local_ver -> $remote_tag"
        log_info "Run 'cpa update' to upgrade."
    fi
}

# ---------------------------------------------------------------------------
# Subcommand: backup / restore
# ---------------------------------------------------------------------------
cmd_backup() {
    local mode='create' name='' dir='' restore_file=''
    while [ $# -gt 0 ]; do
        case "$1" in
            -l|--list) mode='list'; shift;;
            -r|--restore) mode='restore'; restore_file="$2"; shift 2;;
            -n|--name) name="$2"; shift 2;;
            -d|--dir)  dir="$2"; shift 2;;
            *) die "backup: unknown arg: $1";;
        esac
    done
    [ -z "$dir" ] && dir="$INSTALL_DIR/backups"
    mkdir -p "$dir"

    if [ "$mode" = 'list' ]; then
        local items; items="$(ls -1t "$dir"/cpa-*.tar.gz 2>/dev/null || true)"
        if [ -z "$items" ]; then log_info "No backups in $dir"; return 0; fi
        log_info "Backups in $dir :"
        printf '%s\n' "$items" | while IFS= read -r f; do
            printf '    %s  %10d B  %s\n' "$(basename "$f")" "$(stat -c%s "$f" 2>/dev/null || stat -f%z "$f")" "$(date -r "$f" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || stat -f '%Sm' "$f")"
        done
        return 0
    fi

    local auth_dir; auth_dir="$(resolve_auth_dir)"

    if [ "$mode" = 'restore' ]; then
        local zip=''
        if [ -f "$restore_file" ]; then zip="$(cd "$(dirname "$restore_file")" && pwd)/$(basename "$restore_file")"
        elif [ -f "$dir/$restore_file" ]; then zip="$dir/$restore_file"
        else die "Backup not found: $restore_file"; fi
        running_pid >/dev/null && die "cli-proxy-api is running. Run 'cpa stop' before restoring."

        log_warn "About to restore from: $zip"
        log_warn "  -> config.yaml at $CONFIG_PATH"
        log_warn "  -> auth-dir   at $auth_dir"
        read -r -p 'Type YES to proceed: ' ans
        [ "$ans" = 'YES' ] || { log_info 'Aborted.'; return 0; }

        local safety="$dir/pre-restore-$(date '+%Y%m%d-%H%M%S').tar.gz"
        log_info "Taking safety snapshot -> $(basename "$safety")"
        make_backup_archive "$auth_dir" "$safety"

        local stage; stage="$(mktemp -d -t cpa-restore.XXXXXX)"
        tar -xzf "$zip" -C "$stage"
        [ -f "$stage/config.yaml" ] && cp -f "$stage/config.yaml" "$CONFIG_PATH" && log_ok "Restored config.yaml"
        if [ -d "$stage/auth-dir" ]; then
            rm -rf "$auth_dir"; mkdir -p "$auth_dir"
            ( cd "$stage/auth-dir" && tar -cf - . ) | ( cd "$auth_dir" && tar -xf - )
            log_ok "Restored auth-dir ($auth_dir)"
        fi
        rm -rf "$stage"
        log_ok "Restore complete. Safety snapshot kept at $safety"
        return 0
    fi

    # create
    local stamp; stamp="$(date '+%Y%m%d-%H%M%S')"
    local suffix=''; [ -n "$name" ] && suffix="-$name"
    local out="$dir/cpa-$stamp$suffix.tar.gz"
    log_info "Creating backup ..."
    log_info "  config   : $CONFIG_PATH"
    log_info "  auth-dir : $auth_dir"
    log_info "  output   : $out"
    make_backup_archive "$auth_dir" "$out"
    local size; size="$(stat -c%s "$out" 2>/dev/null || stat -f%z "$out")"
    log_ok "Backup written ($size B)"
}

make_backup_archive() {
    local auth_dir="$1" dest="$2"
    local stage; stage="$(mktemp -d -t cpa-bkup.XXXXXX)"
    [ -f "$CONFIG_PATH" ] && cp -f "$CONFIG_PATH" "$stage/config.yaml"
    if [ -d "$auth_dir" ]; then
        mkdir -p "$stage/auth-dir"
        ( cd "$auth_dir" && tar -cf - . 2>/dev/null ) | ( cd "$stage/auth-dir" && tar -xf - ) || true
    fi
    ( cd "$stage" && tar -czf "$dest" . )
    rm -rf "$stage"
}

# ---------------------------------------------------------------------------
# Help + interactive menu
# ---------------------------------------------------------------------------
show_help() {
    cat <<'EOF'
cpa - CLIProxyAPI controller (macOS / Linux)

Usage:
  cpa                              # interactive menu
  cpa <command> [options...]

Commands:
  install    Fresh install: download release, create config.yaml from
             config.example.yaml, optionally add symlink to $PATH.
             Options: --version <tag> --proxy <url> --force --add-to-path
  update     Pull latest release, verify SHA-256, show config.example diff.
             Options: --version <tag> --force --restart --no-stop --proxy <url>
                      --keep-archive --skip-config-sync
  uninstall  Stop instance, remove release artifacts. User data preserved
             by default (config.yaml, auth-dir, backups/).
             Options: --purge --keep-config --keep-auth --keep-backups
                      --remove-from-path --yes
  start      Launch cli-proxy-api.
             Options: --background --tui --standalone --config <path>
                      --log-file <path> --force  (extra args pass through)
  stop       Kill the running cli-proxy-api.
  restart    Stop then start. Options: --background
  status     Show install dir, version, running PID, listening port.
  version    Compare installed vs latest GitHub release.
             Options: --tag <release> --proxy <url>
  backup     Snapshot config.yaml + auth-dir into ./backups/cpa-*.tar.gz.
             Options: --name <tag> --dir <path> --list --restore <file>
  help       Show this message.

Examples:
  cpa install --add-to-path
  cpa update --force
  cpa update --version v6.9.30 --restart
  cpa start --background
  cpa backup --name pre-v7
  cpa uninstall --purge --remove-from-path --yes
EOF
}

interactive_menu() {
    while :; do
        echo
        printf '%b==== CLI Proxy API Controller ====%b\n' "$C_CYAN" "$C_OFF"
        local v; v="$(get_installed_version || echo '')"
        local ver_str="${v:+v$v}"; [ -z "$ver_str" ] && ver_str='(not detected)'
        local pid sp scheme port run_str='stopped'
        if pid="$(running_pid)"; then
            sp=($(config_port_scheme)); scheme="${sp[0]:-http}"; port="${sp[1]:-}"
            if [ -n "$port" ]; then run_str="running (PID $pid) $scheme://localhost:$port"
            else run_str="running (PID $pid)"; fi
        fi
        printf 'Version: %s   Status: %s\n\n' "$ver_str" "$run_str"
        cat <<'EOF'
   [1] install          - first-time install (generates config.yaml)
   [2] update           - pull latest release
   [3] update --force   - reinstall current release
   [4] start (bg)       - launch in background
   [5] start (fg)       - launch in foreground
   [6] start --tui      - terminal UI
   [7] stop
   [8] restart (bg)
   [9] status
  [10] version          - local vs latest remote
  [11] backup           - snapshot config + auth-dir
  [12] list backups
  [13] uninstall        - remove release artifacts (keeps user data)
   [0] exit
EOF
        read -r -p 'Select: ' choice
        case "$choice" in
            1)  cmd_install ;;
            2)  cmd_update ;;
            3)  cmd_update --force ;;
            4)  cmd_start --background --force ;;
            5)  cmd_start --force; return ;;
            6)  cmd_start --tui --force; return ;;
            7)  cmd_stop ;;
            8)  cmd_stop; cmd_start --background ;;
            9)  cmd_status ;;
            10) cmd_version ;;
            11) cmd_backup ;;
            12) cmd_backup --list ;;
            13) cmd_uninstall ;;
            0)  return ;;
            '') continue ;;
            *)  log_warn "Unknown option: $choice" ;;
        esac
    done
}

# ---------------------------------------------------------------------------
# Dispatch
# ---------------------------------------------------------------------------
main() {
    if [ $# -eq 0 ]; then interactive_menu; return; fi
    local cmd="$1"; shift
    case "$cmd" in
        install)   cmd_install   "$@" ;;
        update)    cmd_update    "$@" ;;
        uninstall) cmd_uninstall "$@" ;;
        start)     cmd_start     "$@" ;;
        stop)      cmd_stop      "$@" ;;
        restart)   cmd_restart   "$@" ;;
        status)    cmd_status    "$@" ;;
        version)   cmd_version   "$@" ;;
        backup)    cmd_backup    "$@" ;;
        help|-h|--help) show_help ;;
        *) log_err "Unknown command: $cmd"; show_help; exit 1 ;;
    esac
}

main "$@"
