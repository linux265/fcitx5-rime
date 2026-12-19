#!/usr/bin/env bash
# =============================================================================
# fcitx5 + Rime（雾凇拼音）跨发行版安装脚本
#
# 功能:
#   - 自动识别发行版和包管理器，安装 fcitx5、fcitx5-rime、前端模块、中文字体
#   - 安装/更新雾凇拼音（rime-ice），只保留 rime_ice（全拼）方案
#   - 设置 Rime 默认中文、候选 9 个，fcitx5 默认输入法为 Rime
#   - 配置 X11 / Wayland 输入法环境变量、桌面自启动
#   - 可选预编译词典，安装后即可使用
#
# 用法:
#   bash install.sh                  # 安装 / 更新（可重复执行）
#   bash install.sh --dry-run        # 只预览，不做修改
#   bash install.sh --skip-deps      # 不装系统包，只配置用户目录
#   bash install.sh --rime-dir DIR   # 使用本地 rime-ice 目录 / full.zip / tar.gz
#   bash install.sh --uninstall      # 卸载用户配置（保留系统软件包）
#
# 支持: Debian/Ubuntu/Mint、Fedora/RHEL、Arch/Manjaro、openSUSE、
#       Alpine、Void Linux；其他发行版可手动装包后加 --skip-deps。
# 系统软件包需要 sudo；Rime / fcitx5 配置全部在用户目录内。
# 本目录带 vendor/rime-ice-full.tar.gz 时可完全离线安装。
# =============================================================================
set -Eeuo pipefail
ulimit -c 0 2>/dev/null || true

# ----------------------------- 可自定义参数 ---------------------------------
RIME_SCHEMA="rime_ice"
RIME_PAGE_SIZE=9
VENDOR_ARCHIVE_NAME="rime-ice-full.tar.gz"

# 雾凇拼音下载地址（没有 vendor 时按顺序尝试，国内镜像优先）
RIME_URLS=(
    "https://mirror.nju.edu.cn/github-release/iDvel/rime-ice/LatestRelease/full.zip"
    "https://github.com/iDvel/rime-ice/releases/latest/download/full.zip"
    "https://ghproxy.net/https://github.com/iDvel/rime-ice/releases/latest/download/full.zip"
    "https://github.com/iDvel/rime-ice/archive/refs/heads/main.tar.gz"
    "https://ghproxy.net/https://github.com/iDvel/rime-ice/archive/refs/heads/main.tar.gz"
)

# ----------------------------- 路径与常量 -----------------------------------
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd || true)"
VENDOR_DIR="$SCRIPT_DIR/vendor"
VENDOR_ARCHIVE="$VENDOR_DIR/$VENDOR_ARCHIVE_NAME"
VENDOR_RIME_DIR="$VENDOR_DIR/rime-ice"

DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share}"
CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
RIME_DIR="$DATA_HOME/fcitx5/rime"
FCITX_DIR="$CONFIG_HOME/fcitx5"
STATE_DIR="$CONFIG_HOME/fcitx5-rime-installer"
BACKUP_DIR="$STATE_DIR/backups"
RIME_MARKER="$RIME_DIR/.fcitx5-rime-installer"

MARK_BEGIN="# >>> fcitx5-rime >>>"
MARK_END="# <<< fcitx5-rime <<<"

# ----------------------------- 运行时变量 -----------------------------------
DRY_RUN=false
SKIP_DEPS=false
NO_FONT=false
NO_RESTART=false
FORCE=false
UNINSTALL=false
ASSUME_YES=false
RIME_SRC=""
RIME_URL=""
RIME_SRC_DIR=""
TMP_DIR=""
PM="unknown"
DISTRO="Linux"
SUDO=()
DL=""
ENV_MODE="x11"
FONT_PKGS=()
RIME_DEPLOYER_SHARED=""

# ----------------------------- 输出工具 -------------------------------------
if [ -t 1 ]; then
    C_INFO='\033[1;34m'; C_OK='\033[1;32m'; C_WARN='\033[1;33m'; C_ERR='\033[1;31m'; C_OFF='\033[0m'
else
    C_INFO=''; C_OK=''; C_WARN=''; C_ERR=''; C_OFF=''
fi

info() { printf "${C_INFO}==>${C_OFF} %s\n" "$*"; }
ok()   { printf "${C_OK}  ✓${C_OFF} %s\n" "$*"; }
warn() { printf "${C_WARN}  !${C_OFF} %s\n" "$*" >&2; }
die()  { printf "${C_ERR}ERROR:${C_OFF} %s\n" "$*" >&2; exit 1; }

have() { command -v "$1" >/dev/null 2>&1; }

fcitx_running() {
    have fcitx5-remote || return 1
    # 没有图形/DBus 会话时 fcitx5-remote 可能直接崩溃，先做环境判断
    if [ -z "${DISPLAY:-}" ] && [ -z "${WAYLAND_DISPLAY:-}" ] \
        && [ -z "${DBUS_SESSION_BUS_ADDRESS:-}" ]; then
        return 1
    fi
    fcitx5-remote --check >/dev/null 2>&1
}

cleanup() {
    if [ -n "$TMP_DIR" ] && [ -d "$TMP_DIR" ]; then
        rm -rf -- "$TMP_DIR"
    fi
}
trap cleanup EXIT

run() {
    if $DRY_RUN; then
        printf '  %b[dry-run]%b' "$C_INFO" "$C_OFF"
        printf ' %q' "$@"
        printf '\n'
    else
        "$@"
    fi
}

make_dir() {
    $DRY_RUN && return 0
    mkdir -p -- "$1"
}

write_file() {  # write_file PATH  （内容从 stdin 读取）
    local path=$1
    if $DRY_RUN; then
        info "[dry-run] 写入 $path"
        cat >/dev/null
    else
        mkdir -p -- "$(dirname -- "$path")"
        cat > "$path"
    fi
}

backup_file() {  # backup_file SRC [LABEL]
    local src=$1 label=${2:-$(basename -- "$1")}
    [ -e "$src" ] || return 0
    if $DRY_RUN; then
        info "[dry-run] 备份 $src"
        return 0
    fi
    mkdir -p -- "$BACKUP_DIR"
    local dest="$BACKUP_DIR/${label}.$(date +%Y%m%d-%H%M%S).$$"
    if cp -a -- "$src" "$dest"; then
        ok "已备份: $src -> $dest"
    else
        warn "备份失败: $src"
    fi
}

strip_block() {  # 删除文件中的标记块
    local file=$1
    [ -f "$file" ] || return 0
    $DRY_RUN && return 0
    local tmp="${file}.fcitx5-rime.tmp.$$"
    awk -v b="$MARK_BEGIN" -v e="$MARK_END" '
        $0 == b { skip=1; next }
        $0 == e { skip=0; next }
        !skip { print }
    ' "$file" > "$tmp"
    mv -- "$tmp" "$file"
}

append_block() {  # append_block FILE CONTENT
    local file=$1 content=$2
    if $DRY_RUN; then
        info "[dry-run] 更新配置块: $file"
        return 0
    fi
    mkdir -p -- "$(dirname -- "$file")"
    touch -- "$file"
    strip_block "$file"
    if [ -s "$file" ] && [ -n "$(tail -c 1 -- "$file")" ]; then
        printf '\n' >> "$file"
    fi
    {
        printf '%s\n' "$MARK_BEGIN"
        printf '%s\n' "$content"
        printf '%s\n' "$MARK_END"
    } >> "$file"
}

usage() {
    cat <<'USAGE'
fcitx5 + Rime（雾凇拼音）跨发行版安装脚本

用法:
  bash install.sh [选项]

选项:
  -n, --dry-run        只预览将要执行的改动，不做任何修改
  -y, --yes            预留参数（当前脚本无交互提示）
      --skip-deps      不安装系统软件包，只配置用户目录
                       （无 root、容器、不可变系统或已手动装包时使用）
      --no-font        不安装中文字体
      --no-restart     安装后不自动重启 fcitx5
      --force          覆盖已有 Rime 自定义配置；备份失败时也继续
      --rime-dir PATH  使用本地 rime-ice 目录，或 full.zip / tar.gz 压缩包
      --rime-url URL   从指定 URL 下载 rime-ice（zip / tar.gz）
      --uninstall      卸载脚本写入的用户配置（保留系统软件包）
  -h, --help           显示本帮助

支持的系统（自动识别包管理器）:
  Debian / Ubuntu / Linux Mint      apt
  Fedora / RHEL / CentOS            dnf
  Arch Linux / Manjaro              pacman
  openSUSE                          zypper
  Alpine Linux                      apk
  Void Linux                        xbps

示例:
  bash install.sh --dry-run
  bash install.sh
  bash install.sh --skip-deps --rime-dir ~/Downloads/full.zip
  bash install.sh --uninstall

安装完成后需要注销并重新登录一次，输入法环境变量才会对所有程序生效。
USAGE
}

# ----------------------------- 发行版 / 包管理器 ----------------------------
detect_pm() {
    if have apt-get; then
        PM=apt
    elif have dnf; then
        PM=dnf
    elif have pacman; then
        PM=pacman
    elif have zypper; then
        PM=zypper
    elif have apk; then
        PM=apk
    elif have xbps-install; then
        PM=xbps
    else
        PM=unknown
    fi
}

distro_name() {
    if [ -r /etc/os-release ]; then
        ( . /etc/os-release 2>/dev/null; printf '%s' "${PRETTY_NAME:-${NAME:-Linux}}" )
    else
        uname -s
    fi
}

pkg_installed() {
    local p=$1
    case "$PM" in
        apt)
            dpkg-query -W -f='${Status}' "$p" 2>/dev/null | grep -q 'install ok installed'
            ;;
        dnf|zypper)
            rpm -q "$p" >/dev/null 2>&1
            ;;
        pacman)
            pacman -Q "$p" >/dev/null 2>&1
            ;;
        apk)
            apk info -e "$p" >/dev/null 2>&1
            ;;
        xbps)
            xbps-query "$p" >/dev/null 2>&1
            ;;
        *)
            return 1
            ;;
    esac
}

refresh_pm() {
    case "$PM" in
        apt)
            run "${SUDO[@]}" env DEBIAN_FRONTEND=noninteractive apt-get update -qq \
                || warn "apt-get update 失败，继续尝试使用现有缓存"
            ;;
        pacman)
            if ! compgen -G '/var/lib/pacman/sync/*.db' >/dev/null 2>&1; then
                run "${SUDO[@]}" pacman -Sy --noconfirm || warn "pacman -Sy 失败"
            fi
            ;;
        zypper)
            run "${SUDO[@]}" zypper --non-interactive refresh || warn "zypper refresh 失败"
            ;;
        apk)
            run "${SUDO[@]}" apk update || warn "apk update 失败"
            ;;
        xbps)
            run "${SUDO[@]}" xbps-install -S || warn "xbps 同步失败"
            ;;
        dnf)
            :
            ;;
    esac
}

install_pkgs() {
    [ "$#" -gt 0 ] || return 0
    case "$PM" in
        apt)
            run "${SUDO[@]}" env DEBIAN_FRONTEND=noninteractive apt-get install -y "$@"
            ;;
        dnf)
            run "${SUDO[@]}" dnf install -y "$@"
            ;;
        pacman)
            run "${SUDO[@]}" pacman -S --needed --noconfirm "$@"
            ;;
        zypper)
            run "${SUDO[@]}" zypper --non-interactive install "$@"
            ;;
        apk)
            run "${SUDO[@]}" apk add --no-cache "$@"
            ;;
        xbps)
            run "${SUDO[@]}" xbps-install -y "$@"
            ;;
        *)
            return 1
            ;;
    esac
}

install_optional_pkgs() {
    local -a optional=("$@")
    [ "${#optional[@]}" -gt 0 ] || return 0
    local -a missing=()
    local p
    for p in "${optional[@]}"; do
        pkg_installed "$p" && continue
        # 预检查可用性：避免源缺包时刷屏报错；dry-run 未刷新索引时结果可能不准
        case "$PM" in
            apt)
                if ! apt-cache show "$p" >/dev/null 2>&1; then
                    warn "仓库中未找到可选依赖，跳过: $p"
                    continue
                fi
                ;;
            pacman)
                if ! pacman -Si "$p" >/dev/null 2>&1; then
                    warn "仓库中未找到可选依赖，跳过: $p"
                    continue
                fi
                ;;
            dnf)
                if ! dnf info "$p" >/dev/null 2>&1; then
                    warn "仓库中未找到可选依赖，跳过: $p"
                    continue
                fi
                ;;
            zypper)
                if ! zypper info "$p" >/dev/null 2>&1; then
                    warn "仓库中未找到可选依赖，跳过: $p"
                    continue
                fi
                ;;
            apk)
                if ! apk search -e "$p" >/dev/null 2>&1; then
                    warn "仓库中未找到可选依赖，跳过: $p"
                    continue
                fi
                ;;
            xbps)
                if ! xbps-query -Rs "^${p}$" >/dev/null 2>&1; then
                    warn "仓库中未找到可选依赖，跳过: $p"
                    continue
                fi
                ;;
        esac
        missing+=("$p")
    done
    [ "${#missing[@]}" -gt 0 ] || return 0

    if $DRY_RUN; then
        info "[dry-run] 安装可选依赖: ${missing[*]}"
        return 0
    fi

    if install_pkgs "${missing[@]}" >>"$TMP_DIR/pkg.log" 2>&1; then
        ok "可选依赖已安装"
        return 0
    fi

    warn "批量安装可选依赖失败，改为逐个尝试..."
    for p in "${missing[@]}"; do
        pkg_installed "$p" && continue
        if install_pkgs "$p" >>"$TMP_DIR/pkg.log" 2>&1; then
            ok "可选依赖已安装: $p"
        else
            warn "可选依赖不可用，跳过: $p"
        fi
    done
}

install_cjk_font() {
    if $NO_FONT; then
        info "已指定 --no-font：跳过中文字体安装"
        return 0
    fi

    local count=0
    if have fc-list; then
        count=$(fc-list :lang=zh 2>/dev/null | wc -l) || true
    fi
    if [ "${count:-0}" -gt 0 ]; then
        ok "系统中已有中文字体（${count} 个）"
        return 0
    fi

    if $SKIP_DEPS; then
        warn "未检测到中文字体，且使用了 --skip-deps；请手动安装 Noto CJK / 文泉驿字体"
        return 0
    fi

    local p
    for p in "${FONT_PKGS[@]}"; do
        if pkg_installed "$p"; then
            break
        fi
        if $DRY_RUN; then
            info "[dry-run] 安装中文字体: $p"
            return 0
        fi
        info "安装中文字体: $p"
        if install_pkgs "$p" >>"$TMP_DIR/pkg.log" 2>&1; then
            ok "已安装字体: $p"
            break
        else
            warn "字体包不可用: $p"
        fi
    done

    if have fc-cache; then
        if $DRY_RUN; then
            info "[dry-run] 刷新字体缓存"
        else
            fc-cache -f >/dev/null 2>&1 || true
            ok "已刷新字体缓存"
        fi
    fi
}

install_dependencies() {
    detect_pm
    DISTRO=$(distro_name)
    info "检测到系统: $DISTRO（包管理器: $PM）"

    if $SKIP_DEPS; then
        info "已指定 --skip-deps：跳过系统软件包安装"
        return 0
    fi
    [ "$PM" != "unknown" ] || die "未识别包管理器。请手动安装 fcitx5、fcitx5-rime 后使用 --skip-deps。"

    local -a required=() optional=()
    case "$PM" in
        apt)
            required=(fcitx5 fcitx5-rime)
            optional=(fcitx5-chinese-addons fcitx5-config-qt fcitx5-configtool
                      fcitx5-frontend-gtk2 fcitx5-frontend-gtk3
                      fcitx5-frontend-gtk4 fcitx5-frontend-qt5 fcitx5-frontend-qt6
                      librime-bin librime-plugin-lua librime-plugin-octagram
                      librime-plugin-charcode im-config unzip fontconfig)
            FONT_PKGS=(fonts-noto-cjk fonts-wqy-microhei)
            ;;
        dnf)
            required=(fcitx5 fcitx5-rime)
            optional=(fcitx5-chinese-addons fcitx5-configtool fcitx5-gtk fcitx5-qt fcitx5-autostart
                      librime-tools librime-lua librime-octagram im-chooser unzip fontconfig)
            FONT_PKGS=(google-noto-sans-cjk-ttc-fonts wqy-microhei-fonts)
            ;;
        pacman)
            required=(fcitx5 fcitx5-rime)
            optional=(fcitx5-chinese-addons fcitx5-configtool fcitx5-gtk fcitx5-qt librime unzip fontconfig)
            FONT_PKGS=(noto-fonts-cjk wqy-microhei)
            ;;
        zypper)
            required=(fcitx5 fcitx5-rime)
            optional=(fcitx5-chinese-addons fcitx5-configtool fcitx5-gtk3 fcitx5-gtk4 fcitx5-qt5 fcitx5-qt6
                      librime-tools unzip fontconfig)
            FONT_PKGS=(noto-sans-cjk-fonts noto-sans-sc-fonts wqy-microhei-fonts)
            ;;
        apk)
            required=(fcitx5 fcitx5-rime)
            optional=(fcitx5-chinese-addons fcitx5-configtool fcitx5-gtk fcitx5-qt unzip fontconfig)
            FONT_PKGS=(font-noto-cjk font-wqy-microhei)
            ;;
        xbps)
            required=(fcitx5 fcitx5-rime)
            optional=(fcitx5-chinese-addons fcitx5-configtool fcitx5-gtk fcitx5-qt librime unzip fontconfig)
            FONT_PKGS=(noto-fonts-cjk-ttc noto-fonts-cjk wqy-microhei)
            ;;
    esac

    local -a missing=()
    local p
    for p in "${required[@]}"; do
        pkg_installed "$p" || missing+=("$p")
    done

    if [ "${#missing[@]}" -gt 0 ]; then
        info "安装系统软件包（需要 sudo）: ${missing[*]}"
        refresh_pm
        if ! install_pkgs "${missing[@]}"; then
            die "软件包安装失败。请检查网络/权限，或手动安装后使用 --skip-deps 重试。"
        fi
    else
        ok "fcitx5 / fcitx5-rime 已安装"
    fi

    if [ "${#optional[@]}" -gt 0 ]; then
        install_optional_pkgs "${optional[@]}"
    fi
    install_cjk_font

    if ! $DRY_RUN && [ ! -f /usr/share/fcitx5/addon/rime.conf ]; then
        warn "未找到 /usr/share/fcitx5/addon/rime.conf，fcitx5-rime 可能未正确安装"
    fi
}

# ----------------------------- 雾凇拼音安装 ---------------------------------
find_rime_source() {
    local root=$1 f
    f=$(find "$root" -maxdepth 3 -name rime_ice.schema.yaml 2>/dev/null | head -n1)
    if [ -n "$f" ]; then
        dirname -- "$f"
    fi
}

validate_rime_source() {
    local dir=${1:-}
    [ -n "$dir" ] || return 1
    [ -f "$dir/rime_ice.schema.yaml" ] || return 1
    [ -f "$dir/default.yaml" ] || return 1
    [ -f "$dir/cn_dicts/base.dict.yaml" ] || return 1
    [ -d "$dir/lua" ] || return 1
    [ -d "$dir/opencc" ] || return 1
    return 0
}

extract_archive() {  # extract_archive ARCHIVE DEST
    local archive=$1 dest=$2
    make_dir "$dest"
    case "$archive" in
        *.zip)
            if have unzip; then
                unzip -q -o "$archive" -d "$dest"
            elif have python3; then
                python3 -m zipfile -e "$archive" "$dest"
            else
                return 2
            fi
            ;;
        *.tar.gz|*.tgz)
            tar xzf "$archive" -C "$dest"
            ;;
        *.tar.xz)
            tar xJf "$archive" -C "$dest"
            ;;
        *.tar.bz2)
            tar xjf "$archive" -C "$dest"
            ;;
        *)
            tar xf "$archive" -C "$dest"
            ;;
    esac
}

fetch_to() {
    local url=$1 out=$2
    if [ "$DL" = "curl" ]; then
        curl -fsSL --retry 3 --connect-timeout 15 --speed-limit 1024 --speed-time 60 \
            -o "$out" "$url"
    else
        wget -q --tries=3 --timeout=30 -O "$out" "$url"
    fi
}

prepare_rime_source() {
    if $DRY_RUN; then
        if [ -n "$RIME_SRC" ]; then
            [ -e "$RIME_SRC" ] || die "--rime-dir 指定的路径不存在: $RIME_SRC"
            info "[dry-run] 使用本地 Rime 源: $RIME_SRC"
        elif [ -n "$RIME_URL" ]; then
            info "[dry-run] 将从指定地址下载雾凇拼音: $RIME_URL"
        elif [ -d "$VENDOR_RIME_DIR" ] && [ -f "$VENDOR_RIME_DIR/rime_ice.schema.yaml" ]; then
            info "[dry-run] 使用内置雾凇拼音目录: $VENDOR_RIME_DIR"
        elif [ -f "$VENDOR_ARCHIVE" ]; then
            info "[dry-run] 使用内置雾凇拼音压缩包: $VENDOR_ARCHIVE"
        else
            info "[dry-run] 将下载雾凇拼音（优先南京大学镜像）"
        fi
        return 0
    fi

    if [ -n "$RIME_SRC" ]; then
        [ -e "$RIME_SRC" ] || die "--rime-dir 指定的路径不存在: $RIME_SRC"
        if [ -d "$RIME_SRC" ]; then
            validate_rime_source "$RIME_SRC" \
                || die "目录中未找到完整的雾凇拼音配置（需要 rime_ice.schema.yaml、cn_dicts 等）: $RIME_SRC"
            RIME_SRC_DIR=$RIME_SRC
            ok "使用本地目录: $RIME_SRC_DIR"
            return 0
        fi
        case "$RIME_SRC" in
            *.zip|*.tar.gz|*.tgz|*.tar.xz)
                info "解压本地压缩包: $RIME_SRC"
                make_dir "$TMP_DIR/rime-local"
                extract_archive "$RIME_SRC" "$TMP_DIR/rime-local" \
                    || die "无法解压 $RIME_SRC（需要 unzip 或 tar）"
                RIME_SRC_DIR=$(find_rime_source "$TMP_DIR/rime-local")
                validate_rime_source "$RIME_SRC_DIR" \
                    || die "压缩包中未找到完整的雾凇拼音配置: $RIME_SRC"
                ok "使用本地压缩包: $RIME_SRC"
                return 0
                ;;
            *)
                die "--rime-dir 需要目录或 .zip/.tar.gz 文件: $RIME_SRC"
                ;;
        esac
    fi

    if [ -z "$RIME_URL" ]; then
        if [ -d "$VENDOR_RIME_DIR" ] && validate_rime_source "$VENDOR_RIME_DIR"; then
            RIME_SRC_DIR=$VENDOR_RIME_DIR
            ok "使用内置雾凇拼音目录: $VENDOR_RIME_DIR"
            return 0
        fi

        if [ -f "$VENDOR_ARCHIVE" ]; then
            info "使用内置雾凇拼音压缩包（离线安装）"
            if [ -f "$VENDOR_ARCHIVE.sha256" ] && have sha256sum; then
                if ! ( cd "$VENDOR_DIR" && sha256sum -c "$(basename -- "$VENDOR_ARCHIVE").sha256" >/dev/null 2>&1 ); then
                    die "vendor 压缩包校验失败，可能已损坏。请重新获取，或使用 --rime-dir 指定雾凇拼音包。"
                fi
                ok "内置压缩包校验通过"
            fi
            make_dir "$TMP_DIR/rime-vendor"
            extract_archive "$VENDOR_ARCHIVE" "$TMP_DIR/rime-vendor" \
                || die "解压内置压缩包失败"
            RIME_SRC_DIR=$(find_rime_source "$TMP_DIR/rime-vendor")
            validate_rime_source "$RIME_SRC_DIR" \
                || die "内置压缩包中未找到完整的雾凇拼音配置"
            ok "已解压内置雾凇拼音"
            return 0
        fi
    fi

    if [ -z "$DL" ]; then
        if have curl; then
            DL=curl
        elif have wget; then
            DL=wget
        else
            die "需要 curl 或 wget 下载雾凇拼音。也可把 full.zip 放到 vendor/，或用 --rime-dir 指定。"
        fi
    fi

    local -a urls=()
    if [ -n "$RIME_URL" ]; then
        urls=("$RIME_URL")
    else
        urls=("${RIME_URLS[@]}")
    fi

    local url name archive rc
    for url in "${urls[@]}"; do
        info "下载雾凇拼音: $url"
        name=${url%%\?*}
        name=${name##*/}
        case "$name" in
            *.zip) archive="$TMP_DIR/rime-ice.zip" ;;
            *.tar.gz|*.tgz) archive="$TMP_DIR/rime-ice.tar.gz" ;;
            *) archive="$TMP_DIR/rime-ice.tar.gz" ;;
        esac
        rm -f -- "$archive"
        if ! fetch_to "$url" "$archive"; then
            warn "下载失败，尝试下一个地址..."
            continue
        fi

        rm -rf -- "$TMP_DIR/rime-download"
        make_dir "$TMP_DIR/rime-download"
        rc=0
        extract_archive "$archive" "$TMP_DIR/rime-download" || rc=$?
        if [ "$rc" -eq 2 ]; then
            if ! $SKIP_DEPS; then
                warn "系统缺少 unzip，尝试自动安装..."
                install_pkgs unzip >>"$TMP_DIR/pkg.log" 2>&1 || true
            fi
            rc=0
            extract_archive "$archive" "$TMP_DIR/rime-download" || rc=$?
        fi
        if [ "$rc" -ne 0 ]; then
            warn "解压失败，尝试下一个地址..."
            continue
        fi

        RIME_SRC_DIR=$(find_rime_source "$TMP_DIR/rime-download")
        if validate_rime_source "$RIME_SRC_DIR"; then
            ok "雾凇拼音下载并解压完成"
            return 0
        fi
        warn "下载内容不完整，尝试下一个地址..."
    done

    die "无法获取雾凇拼音。请手动下载 full.zip 后运行: bash install.sh --rime-dir /path/to/full.zip"
}

stop_fcitx() {
    if $DRY_RUN; then
        if fcitx_running; then
            info "[dry-run] 停止运行中的 fcitx5"
        fi
        return 0
    fi
    if fcitx_running; then
        info "停止运行中的 fcitx5..."
        fcitx5-remote -e >/dev/null 2>&1 || true
        sleep 1
    fi
}

backup_rime_dir() {
    local ts dest
    ts=$(date +%Y%m%d-%H%M%S)
    dest="$BACKUP_DIR/rime-$ts.tar.gz"
    if $DRY_RUN; then
        info "[dry-run] 备份现有 Rime 配置到 $dest"
        return 0
    fi
    mkdir -p -- "$BACKUP_DIR"
    info "备份现有 Rime 配置到 $dest ..."
    if tar czf "$dest" -C "$(dirname -- "$RIME_DIR")" "$(basename -- "$RIME_DIR")"; then
        ok "备份完成"
    else
        warn "备份失败"
        if ! $FORCE; then
            die "为避免丢失现有配置，安装已中止。确认不需要备份可加 --force。"
        fi
    fi
}

write_custom_default() {
    local f="$RIME_DIR/default.custom.yaml"
    if [ -f "$f" ] && ! $FORCE && [ -f "$RIME_MARKER" ]; then
        if ! grep -q 'schema: rime_ice' "$f"; then
            warn "现有 default.custom.yaml 未包含 rime_ice 方案，F4 菜单可能不是雾凇拼音"
        fi
        ok "保留已有 default.custom.yaml（如需重置请加 --force）"
        return 0
    fi
    backup_file "$f" "default.custom.yaml"
    write_file "$f" <<YAML
patch:
  # 只保留雾凇拼音（全拼）方案
  schema_list:
    - schema: $RIME_SCHEMA
  # 候选词个数
  menu/page_size: $RIME_PAGE_SIZE
YAML
}

write_custom_ice() {
    local f="$RIME_DIR/rime_ice.custom.yaml"
    if [ -f "$f" ] && ! $FORCE && [ -f "$RIME_MARKER" ]; then
        ok "保留已有 rime_ice.custom.yaml（如需重置请加 --force）"
        return 0
    fi
    backup_file "$f" "rime_ice.custom.yaml"
    write_file "$f" <<'YAML'
patch:
  # 启动/切换窗口时默认进入中文模式（雾凇拼音）
  switches/@0/reset: 0
YAML
}

deploy_rime() {
    if ! have rime_deployer; then
        info "未找到 rime_deployer，首次启动 fcitx5 时会自动编译词典（约 30-60 秒）"
        return 0
    fi

    local d
    for d in /usr/share/rime-data /usr/share/brise /usr/share/rime; do
        if [ -d "$d" ]; then
            RIME_DEPLOYER_SHARED=$d
            break
        fi
    done
    if [ -z "$RIME_DEPLOYER_SHARED" ]; then
        warn "未找到 Rime 共享数据目录（/usr/share/rime-data），跳过预编译"
        return 0
    fi

    if $DRY_RUN; then
        info "[dry-run] 预编译 Rime 词典: rime_deployer --build $RIME_DIR $RIME_DEPLOYER_SHARED"
        return 0
    fi

    info "预编译 Rime 词典（约 20-60 秒）..."
    local log="$TMP_DIR/rime-deploy.log"
    if ( cd /tmp && rime_deployer --build "$RIME_DIR" "$RIME_DEPLOYER_SHARED" ) >"$log" 2>&1; then
        ok "词典预编译完成"
    else
        warn "词典预编译失败，首次启动 fcitx5 时会自动重试"
        tail -n 20 -- "$log" >&2 || true
    fi
}

install_rime() {
    prepare_rime_source
    info "安装雾凇拼音到 $RIME_DIR"
    stop_fcitx

    if [ -d "$RIME_DIR" ] && [ -n "$(ls -A "$RIME_DIR" 2>/dev/null)" ] && [ ! -f "$RIME_MARKER" ]; then
        backup_rime_dir
    fi

    make_dir "$RIME_DIR"
    if $DRY_RUN; then
        info "[dry-run] 复制雾凇拼音文件（保留 userdb/sync，删除旧 build）"
    else
        ( cd "$RIME_SRC_DIR" && tar cf - \
            --exclude='./build' \
            --exclude='./sync' \
            --exclude='*.userdb' \
            --exclude='./installation.yaml' \
            --exclude='./user.yaml' \
            --exclude='*.custom.yaml' \
            --exclude='.git' \
            --exclude='.github' \
            --exclude='.gitignore' \
            --exclude='AGENTS.md' \
            --exclude='README.md' \
            . ) | ( cd "$RIME_DIR" && tar xf - )
        rm -rf -- "$RIME_DIR/build"
    fi

    write_custom_default
    write_custom_ice

    write_file "$RIME_MARKER" <<EOF
installed_by=fcitx5-rime-installer
installed_at=$(date '+%Y-%m-%dT%H:%M:%S%z')
source=$RIME_SRC_DIR
EOF

    deploy_rime
}

# ----------------------------- fcitx5 配置 ----------------------------------
write_fcitx_profile_fresh() {
    write_file "$FCITX_DIR/profile" <<'EOF'
[Groups/0]
# Group Name
Name=Default
# Layout
Default Layout=us
# Default Input Method
DefaultIM=rime

[Groups/0/Items/0]
# Name
Name=keyboard-us
Layout=

[Groups/0/Items/1]
# Name
Name=rime
Layout=

[GroupOrder]
0=Default
EOF
}

group0_item_names() {
    local profile=$1
    awk '
        /^\[Groups\/0\/Items\/[0-9]+\][[:space:]]*$/ { initem=1; next }
        /^\[/ { initem=0 }
        initem && /^Name=/ { sub(/^Name=/, ""); print }
    ' "$profile"
}

set_profile_default_im() {
    local im=$1 profile=$2
    [ -f "$profile" ] || return 0
    grep -q '^\[Groups/0\][[:space:]]*$' "$profile" || return 0
    local tmp="${profile}.tmp.$$"
    awk -v im="$im" '
        /^\[Groups\/0\][[:space:]]*$/ { print; print "DefaultIM=" im; in0=1; next }
        /^\[/ { in0=0 }
        in0 && /^DefaultIM=/ { next }
        { print }
    ' "$profile" > "$tmp"
    mv -- "$tmp" "$profile"
}

merge_fcitx_profile() {
    local profile="$FCITX_DIR/profile"

    if [ ! -f "$profile" ]; then
        if [ ! -f "$STATE_DIR/profile.orig" ] && [ ! -f "$STATE_DIR/profile.orig.absent" ]; then
            if $DRY_RUN; then
                info "[dry-run] 记录安装前不存在 fcitx5 profile"
            else
                mkdir -p -- "$STATE_DIR"
                : > "$STATE_DIR/profile.orig.absent"
            fi
        fi
        write_fcitx_profile_fresh
        return 0
    fi

    if [ ! -f "$STATE_DIR/profile.orig" ] && [ ! -f "$STATE_DIR/profile.orig.absent" ]; then
        if $DRY_RUN; then
            info "[dry-run] 备份原始 fcitx5 profile 到 $STATE_DIR/profile.orig"
        else
            mkdir -p -- "$STATE_DIR"
            cp -a -- "$profile" "$STATE_DIR/profile.orig" \
                && ok "已备份原始 fcitx5 profile"
        fi
    fi

    if $DRY_RUN; then
        info "[dry-run] 确保 $profile 的默认输入法为 Rime"
        return 0
    fi

    if ! grep -q '^\[Groups/0\][[:space:]]*$' "$profile"; then
        warn "现有 profile 中没有 [Groups/0]，将重写为默认 Rime 配置（原文件已备份）"
        write_fcitx_profile_fresh
        return 0
    fi

    # 组 0 的 DefaultIM 统一设为 rime
    local tmp="${profile}.tmp.$$"
    awk '
        /^\[Groups\/0\][[:space:]]*$/ { print; print "DefaultIM=rime"; in0=1; next }
        /^\[/ { in0=0 }
        in0 && /^DefaultIM=/ { next }
        { print }
    ' "$profile" > "$tmp"
    mv -- "$tmp" "$profile"

    local item_names count max next_idx
    item_names=$(group0_item_names "$profile")
    count=$(printf '%s\n' "$item_names" | grep -c . || true)
    max=$(awk '
        /^\[Groups\/0\/Items\/[0-9]+\][[:space:]]*$/ {
            s=$0
            sub(/^\[Groups\/0\/Items\//, "", s)
            sub(/\][[:space:]]*$/, "", s)
            if (s+0 > m) m=s+0
        }
        END { print m+0 }
    ' "$profile")
    next_idx=$((max + 1))
    if [ "${count:-0}" -eq 0 ]; then
        next_idx=0
    fi

    if ! printf '%s\n' "$item_names" | grep -qx 'keyboard-us'; then
        printf '\n[Groups/0/Items/%d]\nName=keyboard-us\nLayout=\n' "$next_idx" >> "$profile"
        next_idx=$((next_idx + 1))
        ok "已在输入法组中加入 keyboard-us"
    fi

    if ! printf '%s\n' "$item_names" | grep -qx 'rime'; then
        printf '\n[Groups/0/Items/%d]\nName=rime\nLayout=\n' "$next_idx" >> "$profile"
        ok "已在输入法组中加入 Rime"
    fi
}

configure_fcitx_profile() {
    make_dir "$FCITX_DIR"
    merge_fcitx_profile

    local addon_conf="$FCITX_DIR/addon/rime.conf"
    if [ -f "$addon_conf" ] && grep -q '^Enabled=False' "$addon_conf"; then
        backup_file "$addon_conf" "rime-addon.conf"
        if ! $DRY_RUN; then
            sed -i 's/^Enabled=False/Enabled=True/' "$addon_conf"
        fi
        ok "已启用 Rime 插件"
    fi
}

# ----------------------------- 桌面环境配置 ---------------------------------
detect_env_mode() {
    local desktop lower
    desktop="${XDG_CURRENT_DESKTOP:-}"
    lower=$(printf '%s' "$desktop" | tr '[:upper:]' '[:lower:]')

    if [ "${XDG_SESSION_TYPE:-}" = "wayland" ]; then
        case "$lower" in
            *kde*|*plasma*) ENV_MODE="kde-wayland" ;;
            *gnome*|*unity*) ENV_MODE="gnome-wayland" ;;
            *) ENV_MODE="wayland" ;;
        esac
    elif [ -n "${WAYLAND_DISPLAY:-}" ]; then
        case "$lower" in
            *kde*|*plasma*) ENV_MODE="kde-wayland" ;;
            *gnome*|*unity*) ENV_MODE="gnome-wayland" ;;
            *) ENV_MODE="wayland" ;;
        esac
    else
        ENV_MODE="x11"
    fi
}

build_env_pairs() {
    ENV_KEYS=()
    ENV_VALS=()
    case "$ENV_MODE" in
        kde-wayland)
            # KDE Wayland 虚拟键盘前端通常不需要手动设置 GTK/QT_IM_MODULE。
            ENV_KEYS=(XMODIFIERS QT_IM_MODULE)
            ENV_VALS=('@im=fcitx' fcitx)
            ;;
        gnome-wayland)
            # Wayland 下避免设置 GTK_IM_MODULE，以免 GTK 退回旧 IM 路径。
            ENV_KEYS=(QT_IM_MODULE QT_IM_MODULES XMODIFIERS SDL_IM_MODULE GLFW_IM_MODULE INPUT_METHOD)
            ENV_VALS=(fcitx 'wayland;fcitx' '@im=fcitx' fcitx ibus fcitx)
            ;;
        wayland)
            ENV_KEYS=(QT_IM_MODULE XMODIFIERS SDL_IM_MODULE GLFW_IM_MODULE INPUT_METHOD)
            ENV_VALS=(fcitx '@im=fcitx' fcitx ibus fcitx)
            ;;
        *)
            ENV_KEYS=(GTK_IM_MODULE QT_IM_MODULE XMODIFIERS SDL_IM_MODULE GLFW_IM_MODULE INPUT_METHOD)
            ENV_VALS=(fcitx fcitx '@im=fcitx' fcitx ibus fcitx)
            ;;
    esac
}

write_environment_d() {
    local envdir="$CONFIG_HOME/environment.d"
    local envfile="$envdir/90-fcitx5.conf"
    local i
    make_dir "$envdir"
    {
        echo "# Generated by fcitx5-rime installer"
        echo "# 桌面: ${XDG_CURRENT_DESKTOP:-unknown} / 会话: ${XDG_SESSION_TYPE:-unknown}"
        echo "# 修改后需要注销并重新登录才会生效。"
        for i in "${!ENV_KEYS[@]}"; do
            case "${ENV_VALS[$i]}" in
                *[\;\ ]*) printf '%s="%s"\n' "${ENV_KEYS[$i]}" "${ENV_VALS[$i]}" ;;
                *)        printf '%s=%s\n' "${ENV_KEYS[$i]}" "${ENV_VALS[$i]}" ;;
            esac
        done
    } | write_file "$envfile"
}

build_shell_block() {
    local block="" i
    for i in "${!ENV_KEYS[@]}"; do
        block+="export ${ENV_KEYS[$i]}=\"${ENV_VALS[$i]}\""$'\n'
    done
    printf '%s' "$block"
}

write_shell_profile_blocks() {
    local block
    block=$(build_shell_block)
    append_block "$HOME/.xprofile" "$block"
    append_block "$HOME/.profile" "$block"
}

write_plasma_env() {
    local desktop lower
    desktop="${XDG_CURRENT_DESKTOP:-}"
    lower=$(printf '%s' "$desktop" | tr '[:upper:]' '[:lower:]')
    case "$lower" in
        *kde*|*plasma*) ;;
        *) return 0 ;;
    esac

    local dir="$CONFIG_HOME/plasma-workspace/env"
    local file="$dir/fcitx5.sh"
    local i
    make_dir "$dir"
    {
        echo "#!/bin/sh"
        echo "# Generated by fcitx5-rime installer"
        for i in "${!ENV_KEYS[@]}"; do
            printf 'export %s="%s"\n' "${ENV_KEYS[$i]}" "${ENV_VALS[$i]}"
        done
    } | write_file "$file"
    if ! $DRY_RUN; then
        chmod 0755 -- "$file" 2>/dev/null || true
    fi
}

configure_im_config() {
    have im-config || return 0

    if grep -q '^run_im fcitx5' "$HOME/.xinputrc" 2>/dev/null; then
        ok "im-config 已设置为 fcitx5"
        return 0
    fi

    if [ -f "$HOME/.xinputrc" ] && [ ! -f "$STATE_DIR/xinputrc.orig" ]; then
        if $DRY_RUN; then
            info "[dry-run] 备份 ~/.xinputrc"
        else
            mkdir -p -- "$STATE_DIR"
            cp -a -- "$HOME/.xinputrc" "$STATE_DIR/xinputrc.orig" \
                && ok "已备份 ~/.xinputrc"
        fi
    elif [ ! -f "$HOME/.xinputrc" ] && [ ! -f "$STATE_DIR/xinputrc.orig.absent" ]; then
        if $DRY_RUN; then
            info "[dry-run] 记录安装前不存在 ~/.xinputrc"
        else
            mkdir -p -- "$STATE_DIR"
            : > "$STATE_DIR/xinputrc.orig.absent"
        fi
    fi

    info "设置 im-config 默认输入法为 fcitx5..."
    run im-config -n fcitx5 || warn "im-config 设置失败，环境变量配置仍然有效"
}

disable_ibus_autostart() {
    local f base disabled
    local -a candidates=(
        "$CONFIG_HOME/autostart/org.freedesktop.IBus.Panel.desktop"
        "$CONFIG_HOME/autostart/org.freedesktop.IBus.session.GNOME.desktop"
        "$CONFIG_HOME/autostart/ibus-daemon.desktop"
    )
    # 也处理其他常见 IBus autostart 文件名
    local extra
    for extra in "$CONFIG_HOME"/autostart/*ibus*.desktop "$CONFIG_HOME"/autostart/*IBus*.desktop; do
        [ -e "$extra" ] && candidates+=("$extra")
    done

    local seen=" "
    for f in "${candidates[@]}"; do
        [ -f "$f" ] || continue
        [[ "$seen" == *" $f "* ]] && continue
        seen+=" $f "
        base=$(basename -- "$f")
        disabled="${f}.disabled-by-fcitx5-rime"
        if $DRY_RUN; then
            info "[dry-run] 禁用 IBus 自启动: $f"
            continue
        fi
        mkdir -p -- "$STATE_DIR"
        if mv -- "$f" "$disabled"; then
            printf '%s\n' "$f" >> "$STATE_DIR/ibus-autostart.disabled.list"
            ok "已禁用 IBus 自启动: $base（已改名为 $(basename -- "$disabled")）"
        else
            warn "无法禁用 IBus 自启动: $f"
        fi
    done
}

print_wm_autostart_hint() {
    local desktop lower
    desktop="${XDG_CURRENT_DESKTOP:-${DESKTOP_SESSION:-}}"
    lower=$(printf '%s' "$desktop" | tr '[:upper:]' '[:lower:]')
    case "$lower" in
        *i3*)
            warn "i3 通常不读取 XDG autostart，请手动添加: exec_always --no-startup-id fcitx5 -d"
            ;;
        *sway*)
            warn "Sway 通常不读取 XDG autostart，请手动添加: exec fcitx5 -d"
            ;;
        *hyprland*)
            warn "Hyprland 请手动添加: exec-once = fcitx5 -d"
            ;;
        *openbox*)
            warn "Openbox 请手动添加到 ~/.config/openbox/autostart: fcitx5 -d &"
            ;;
    esac
}

configure_autostart() {
    local autostart="$CONFIG_HOME/autostart/org.fcitx.Fcitx5.desktop"

    if [ -f /etc/xdg/autostart/org.fcitx.Fcitx5.desktop ]; then
        ok "系统已配置 fcitx5 自启动"
        return 0
    fi

    if [ -f "$autostart" ] && ! grep -qF 'Generated by fcitx5-rime installer' "$autostart"; then
        ok "保留已有 fcitx5 自启动文件"
        return 0
    fi

    make_dir "$(dirname -- "$autostart")"
    write_file "$autostart" <<'EOF'
[Desktop Entry]
Type=Application
Name=Fcitx 5
GenericName=Input Method
Comment=Start Input Method
Exec=fcitx5 -d
Icon=fcitx
Terminal=false
Categories=System;Utility;
X-GNOME-Autostart-Phase=Applications
X-GNOME-AutoRestart=false
X-GNOME-Autostart-Notify=false
X-KDE-autostart-after=panel
X-KDE-StartupNotify=false
X-KDE-Wayland-VirtualKeyboard=true
X-KDE-Wayland-Interfaces=org_kde_plasma_window_management
# Generated by fcitx5-rime installer
EOF
}

configure_environment() {
    detect_env_mode
    build_env_pairs
    info "配置输入法环境变量（模式: $ENV_MODE）"
    write_environment_d
    write_shell_profile_blocks
    write_plasma_env
    configure_im_config
    disable_ibus_autostart
    configure_autostart
    print_wm_autostart_hint
}

# ----------------------------- 启动 / 验证 ----------------------------------
restart_fcitx() {
    if $NO_RESTART; then
        info "已指定 --no-restart：请手动运行 fcitx5 -d --replace，或注销后重新登录"
        return 0
    fi
    if $DRY_RUN; then
        info "[dry-run] 重启 fcitx5"
        return 0
    fi
    if ! have fcitx5; then
        warn "未找到 fcitx5 可执行文件，跳过重启"
        return 0
    fi

    local has_display=0
    if [ -n "${DISPLAY:-}" ] || [ -n "${WAYLAND_DISPLAY:-}" ]; then
        has_display=1
    fi

    if [ "$has_display" -eq 0 ]; then
        info "当前不是图形会话，登录桌面后 fcitx5 会自动启动"
        return 0
    fi

    info "重启 fcitx5..."
    if have fcitx5-remote; then
        fcitx5-remote -e >/dev/null 2>&1 || true
        sleep 1
    fi
    nohup fcitx5 -d --replace >/dev/null 2>&1 &
    sleep 2

    if fcitx_running; then
        local im
        im=$(fcitx5-remote -n 2>/dev/null || true)
        if [ "$im" = "rime" ]; then
            ok "fcitx5 已启动，当前输入法: Rime"
        else
            warn "fcitx5 已启动，当前输入法: ${im:-未知}（可在托盘或配置工具中切换）"
        fi
    else
        warn "fcitx5 启动检查失败，可运行 fcitx5-diagnose 查看原因"
    fi
}

verify_install() {
    local zh_count=0
    if have fc-list; then
        zh_count=$(fc-list :lang=zh 2>/dev/null | wc -l) || true
    fi

    printf '\n'
    info "安装完成"
    if [ -f /usr/share/fcitx5/addon/rime.conf ]; then
        ok "fcitx5-rime 插件已安装"
    elif ! $SKIP_DEPS; then
        warn "未找到 fcitx5-rime 插件，请检查软件包安装"
    fi
    if [ -d "$RIME_DIR" ]; then
        ok "Rime 配置目录: $RIME_DIR"
    fi
    if [ "${zh_count:-0}" -gt 0 ]; then
        ok "中文字体: ${zh_count} 个字体可用"
    else
        warn "未检测到中文字体，候选框可能显示方块"
    fi
    if [ -f "$RIME_DIR/build/rime_ice.table.bin" ]; then
        ok "Rime 词典已预编译"
    fi

    if fcitx_running; then
        local im
        im=$(fcitx5-remote -n 2>/dev/null || true)
        if [ "$im" = "rime" ]; then
            ok "当前输入法: Rime"
        else
            warn "当前输入法: ${im:-未知}（可用 Ctrl+Space 切换到 Rime）"
        fi
    fi

    case "${LANG:-}${LC_ALL:-}" in
        *[Uu][Tt][Ff]-8*|*[Uu][Tt][Ff]8*) ;;
        *) warn "当前 locale 可能不是 UTF-8，中文候选显示可能异常" ;;
    esac

    cat <<'EOF'

常用快捷键:
  Ctrl+Space   启用 / 关闭 fcitx5
  Shift        中英文切换
  F4           方案 / 功能开关（简繁、Emoji、全角等）
  - =          候选翻页；空格上屏首选
  测试: 输入 wusong，应看到「雾凇」

如果环境变量尚未生效，请注销并重新登录一次。
EOF
}

# ----------------------------- 卸载 -----------------------------------------
remove_marked_file() {
    local file=$1 marker=$2
    [ -f "$file" ] || return 0
    if ! grep -qF "$marker" "$file"; then
        warn "保留非本脚本生成的文件: $file"
        return 0
    fi
    if $DRY_RUN; then
        info "[dry-run] 删除 $file"
    else
        rm -f -- "$file"
        ok "已删除 $file"
    fi
}

remove_block_from() {
    local file=$1
    [ -f "$file" ] || return 0
    if $DRY_RUN; then
        if grep -qF "$MARK_BEGIN" "$file"; then
            info "[dry-run] 从 $file 删除配置块"
        fi
        return 0
    fi
    if grep -qF "$MARK_BEGIN" "$file"; then
        strip_block "$file"
        ok "已从 $file 删除配置块"
    fi
}

restore_ibus_autostart() {
    local list="$STATE_DIR/ibus-autostart.disabled.list"
    [ -f "$list" ] || return 0
    local orig disabled
    while IFS= read -r orig || [ -n "$orig" ]; do
        [ -n "$orig" ] || continue
        disabled="${orig}.disabled-by-fcitx5-rime"
        if [ -f "$disabled" ] && [ ! -f "$orig" ]; then
            if $DRY_RUN; then
                info "[dry-run] 恢复 IBus 自启动: $orig"
            else
                mv -- "$disabled" "$orig"
                ok "已恢复 IBus 自启动: $(basename -- "$orig")"
            fi
        fi
    done < "$list"
    if ! $DRY_RUN; then
        rm -f -- "$list"
    fi
}

uninstall_all() {
    info "卸载 fcitx5 + Rime（雾凇）用户配置"
    info "系统软件包不会被自动卸载。"
    stop_fcitx

    if [ -d "$RIME_DIR" ]; then
        if [ ! -f "$RIME_MARKER" ]; then
            warn "$RIME_DIR 不是由本脚本安装（缺少标记文件），为避免误删已跳过"
        else
            local ts dest
            ts=$(date +%Y%m%d-%H%M%S)
            dest="$BACKUP_DIR/rime-uninstall-$ts.tar.gz"
            if $DRY_RUN; then
                info "[dry-run] 备份并删除 $RIME_DIR"
            else
                mkdir -p -- "$BACKUP_DIR"
                if tar czf "$dest" -C "$(dirname -- "$RIME_DIR")" "$(basename -- "$RIME_DIR")"; then
                    ok "已备份到 $dest"
                    rm -rf -- "$RIME_DIR"
                    ok "已删除 $RIME_DIR"
                else
                    warn "备份失败，为避免丢数据，未删除 $RIME_DIR"
                fi
            fi
        fi
    fi

    remove_marked_file "$CONFIG_HOME/environment.d/90-fcitx5.conf" "Generated by fcitx5-rime installer"
    remove_marked_file "$CONFIG_HOME/plasma-workspace/env/fcitx5.sh" "Generated by fcitx5-rime installer"
    remove_marked_file "$CONFIG_HOME/autostart/org.fcitx.Fcitx5.desktop" "Generated by fcitx5-rime installer"
    remove_block_from "$HOME/.xprofile"
    remove_block_from "$HOME/.profile"
    restore_ibus_autostart

    if [ -f "$STATE_DIR/xinputrc.orig" ]; then
        if $DRY_RUN; then
            info "[dry-run] 恢复 ~/.xinputrc"
        else
            cp -a -- "$STATE_DIR/xinputrc.orig" "$HOME/.xinputrc"
            ok "已恢复 ~/.xinputrc"
        fi
    elif [ -f "$STATE_DIR/xinputrc.orig.absent" ] && [ -f "$HOME/.xinputrc" ] \
        && grep -q '^run_im fcitx5' "$HOME/.xinputrc"; then
        if $DRY_RUN; then
            info "[dry-run] 删除安装时创建的 ~/.xinputrc"
        else
            rm -f -- "$HOME/.xinputrc"
            ok "已删除安装时创建的 ~/.xinputrc"
        fi
    fi

    if [ -f "$STATE_DIR/profile.orig" ]; then
        if $DRY_RUN; then
            info "[dry-run] 恢复原始 fcitx5 profile"
        else
            mkdir -p -- "$FCITX_DIR"
            cp -a -- "$STATE_DIR/profile.orig" "$FCITX_DIR/profile"
            ok "已恢复原始 fcitx5 profile"
        fi
    elif [ -f "$STATE_DIR/profile.orig.absent" ] && [ -f "$FCITX_DIR/profile" ]; then
        if $DRY_RUN; then
            info "[dry-run] 将 fcitx5 默认输入法改为 keyboard-us"
        else
            set_profile_default_im keyboard-us "$FCITX_DIR/profile"
            ok "已将 fcitx5 默认输入法改为 keyboard-us"
        fi
    fi

    printf '\n'
    info "卸载完成。备份保留在: $STATE_DIR"
    case "$PM" in
        apt)    echo "  如需卸载软件包: sudo apt-get remove fcitx5-rime" ;;
        dnf)    echo "  如需卸载软件包: sudo dnf remove fcitx5-rime" ;;
        pacman) echo "  如需卸载软件包: sudo pacman -Rns fcitx5-rime" ;;
        zypper) echo "  如需卸载软件包: sudo zypper remove fcitx5-rime" ;;
        apk)    echo "  如需卸载软件包: sudo apk del fcitx5-rime" ;;
        xbps)   echo "  如需卸载软件包: sudo xbps-remove fcitx5-rime" ;;
    esac
    echo "  注销并重新登录后生效。"
}

# ----------------------------- 主流程 ---------------------------------------
main() {
    while [ "$#" -gt 0 ]; do
        case "$1" in
            -n|--dry-run) DRY_RUN=true ;;
            -y|--yes)     ASSUME_YES=true ;;
            --skip-deps)  SKIP_DEPS=true ;;
            --no-font)    NO_FONT=true ;;
            --no-restart) NO_RESTART=true ;;
            --force)      FORCE=true ;;
            --uninstall)  UNINSTALL=true ;;
            --rime-dir)
                [ "$#" -ge 2 ] || die "--rime-dir 需要一个参数"
                RIME_SRC=$2
                shift
                ;;
            --rime-url)
                [ "$#" -ge 2 ] || die "--rime-url 需要一个参数"
                RIME_URL=$2
                shift
                ;;
            -h|--help)
                usage
                exit 0
                ;;
            *)
                die "未知参数: $1（使用 --help 查看用法）"
                ;;
        esac
        shift
    done

    [ -n "${HOME:-}" ] || die "HOME 环境变量为空，无法安装用户配置"
    [ -n "$SCRIPT_DIR" ] || die "无法确定脚本所在目录"

    if [ "$(id -u)" -eq 0 ] && [ -n "${SUDO_USER:-}" ] && [ "${SUDO_USER}" != "root" ]; then
        die "请不要用 sudo 运行整个脚本；请以 $SUDO_USER 身份运行，脚本会在需要时自行调用 sudo。"
    fi

    detect_pm
    DISTRO=$(distro_name)

    if [ "$(id -u)" -eq 0 ]; then
        SUDO=()
        warn "当前以 root 身份运行：Rime / fcitx5 配置将写入 /root；通常应使用普通用户运行。"
    else
        SUDO=(sudo)
        if ! $SKIP_DEPS && ! $UNINSTALL && ! $DRY_RUN && ! have sudo; then
            die "安装系统软件包需要 sudo；或使用 --skip-deps 仅配置用户目录。"
        fi
    fi

    if [ "$PM" = "unknown" ] && ! $SKIP_DEPS && ! $UNINSTALL; then
        die "未识别包管理器。请手动安装 fcitx5、fcitx5-rime 后使用 --skip-deps。"
    fi
    if have rpm-ostree && [ ! -w /usr ]; then
        warn "检测到 rpm-ostree 不可变系统，建议使用 --skip-deps 并手动 rpm-ostree install 软件包。"
    fi

    TMP_DIR=$(mktemp -d "${TMPDIR:-/tmp}/fcitx5-rime.XXXXXX")

    if $UNINSTALL; then
        uninstall_all
        exit 0
    fi

    info "fcitx5 + Rime（雾凇拼音）安装脚本"
    info "用户: $(id -un)   家目录: $HOME"
    info "系统: $DISTRO   包管理器: $PM"

    install_dependencies
    install_rime
    configure_fcitx_profile
    configure_environment
    restart_fcitx
    verify_install
}

main "$@"
