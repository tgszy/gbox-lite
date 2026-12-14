#!/bin/bash
# shellcheck shell=bash
# shellcheck disable=SC2068
PATH=${PATH}:/bin:/sbin:/usr/bin:/usr/sbin:/usr/local/bin:/usr/local/sbin:~/bin:/opt/homebrew/bin
export PATH
# ===== 临时目录统一入口 =====
# 默认 /tmp，可用 GBOX_TMP 或 TMPDIR 覆盖；路径不能含空格
GBOX_TMP="${GBOX_TMP:-${TMPDIR:-/tmp}}"
GBOX_TMP="${GBOX_TMP%/}"
[ -z "$GBOX_TMP" ] && GBOX_TMP="/tmp"
if printf '%s' "$GBOX_TMP" | grep -q '[[:space:]]'; then
    echo "[ERROR] GBOX_TMP 路径不能包含空格：$GBOX_TMP" >&2
    exit 1
fi
if [ ! -d "$GBOX_TMP" ]; then
    mkdir -p "$GBOX_TMP" 2>/dev/null || { echo "[ERROR] 无法创建临时目录：$GBOX_TMP" >&2; exit 1; }
fi
export GBOX_TMP
# ============================

# ——————————————————————————————————————————————————————————————
# 【分发配置】发布到自己的 GitHub 仓库时，只需改下面三行
# ——————————————————————————————————————————————————————————————
GH_OWNER="${GH_OWNER:-tgszy}"      # GitHub 用户名或组织
GH_REPO="${GH_REPO:-gbox-lite}"          # 仓库名
GH_BRANCH="${GH_BRANCH:-main}"         # 分支名

# 资源基址（镜像/img/mount_ailg 等上游资源，非脚本）
AILG_BASE="${AILG_BASE:-https://ailg.ggbond.org}"
export AILG_BASE

# ——————————————————————————————————————————————————————————————

# ——————————————————————————————————————————————————————————————————————————————————
#  $$$$$$\          $$$$$$$\   $$$$$$\  $$\   $$\ 
# $$  __$$\         $$  __$$\ $$  __$$\ $$ |  $$ |
# $$ /  \__|        $$ |  $$ |$$ /  $$ |\$$\ $$  |
# $$ |$$$$\ $$$$$$\ $$$$$$$\ |$$ |  $$ | \$$$$  / 
# $$ |\_$$ |\______|$$  __$$\ $$ |  $$ | $$  $$<  
# $$ |  $$ |        $$ |  $$ |$$ |  $$ |$$  /\$$\ 
# \$$$$$$  |        $$$$$$$  | $$$$$$  |$$ /  $$ |
#  \______/         \_______/  \______/ \__|  \__|
#
# ——————————————————————————————————————————————————————————————————————————————————
# Copyright (c) 2025 AI老G <https://space.bilibili.com/252166818>
#
# 作者很菜，无法经常更新，不保证适用每个人的环境，请勿用于商业用途；
#
# 如果您喜欢这个脚本，可以请我喝咖啡：https://ailg.ggbond.org/3q.jpg
# ——————————————————————————————————————————————————————————————————————————————————

Green="\033[32m"
Red="\033[31m"
Yellow='\033[33m'
Font="\033[0m"
INFO="[${Green}INFO${Font}]"
ERROR="[${Red}ERROR${Font}]"
WARN="[${Yellow}WARN${Font}]"

function INFO() {
    echo -e "${INFO} ${1}"
}
function ERROR() {
    echo -e "${ERROR} ${1}"
}
function WARN() {
    echo -e "${WARN} ${1}"
}

# 检查curl命令
if ! command -v curl >/dev/null 2>&1; then
    WARN "未找到curl命令,尝试使用wget..."
    if ! command -v wget >/dev/null 2>&1; then
        WARN "未找到wget命令,尝试安装curl..."
        if command -v apt-get >/dev/null 2>&1; then
            apt-get update && apt-get install -y curl
        elif command -v yum >/dev/null 2>&1; then
            yum install -y curl
        elif command -v dnf >/dev/null 2>&1; then
            dnf install -y curl
        elif command -v pacman >/dev/null 2>&1; then
            pacman -Sy curl --noconfirm
        elif command -v apk >/dev/null 2>&1; then
            apk add --no-cache curl
        else
            ERROR "无法安装curl或wget,请手动安装后重试!"
            exit 1
        fi
        
        if ! command -v curl >/dev/null 2>&1; then
            ERROR "curl安装失败,请手动安装后重试!"
            exit 1
        fi
    fi
fi

# 检查root权限
if [[ $EUID -ne 0 ]]; then
    ERROR "此脚本必须以root权限运行!"
    INFO "请使用 sudo -i 切换到root用户后重试"
    exit 1
fi

# 清理函数
cleanup() {
    local temp_files=(
        "${GBOX_TMP}/xy_ailg.sh"
        "${GBOX_TMP}/update_meta_jf.sh"
        "${GBOX_TMP}/share_resources.sh"
        "${GBOX_TMP}/sync_emby_config_ailg.sh"
        "${GBOX_TMP}/cronjob.tmp"
        "${GBOX_TMP}/cron.log"
        "${GBOX_TMP}/xy_utils.sh"
        "${GBOX_TMP}/xy_sync.sh"
    )
    
    for file in "${temp_files[@]}"; do
        [ -f "$file" ] && rm -f "$file" > /dev/null 2>&1
    done
}

# 注册退出清理
trap cleanup EXIT INT TERM

# 脚本分发源：直连 + 两个加速站，实际顺序由下面的网络探测决定
_repo_raw="https://raw.githubusercontent.com/${GH_OWNER}/${GH_REPO}/${GH_BRANCH}"
_raw_base="${_repo_raw}/scripts"
_gh_probe="${_raw_base}/xy_ailg.sh"    # 直接拿真正要下载的脚本试，判得更准
# 传给 xy_utils.sh 的 check_github_direct，让两处探测用同一个目标、同一套判据
export GBOX_PROBE_URL="$_gh_probe"
_ACCEL_URLS=(
    "https://ghfast.top/${_raw_base}"
    "https://github.tbedu.top/${_raw_base}"
)
BASE_URLS=()          # 由 pick_source 按实测结果填充

# 探测直连是否"真的能用"：15 秒内必须把脚本拉下来（>100KB）才算通
# 只看状态码不够 —— 国内常见 200 但速度只有几 KB/s，拉 147KB 会超时失败
# 301/302 不算通：常是被劫持或运营商插页
# 要求 3 次里至少 2 次达标：实测常出现"1 次通、2 次 000"，一次侥幸成功不代表整条链路可用
probe_http() {
    local url="$1" try=1 ok=0 out code size
    while [ $try -le 3 ]; do
        out=$(curl -s -o /dev/null -w '%{http_code}|%{size_download}' \
            --connect-timeout 8 --max-time 15 "$url" 2>/dev/null)
        code="${out%%|*}"
        size="${out##*|}"
        if [ "$code" = "200" ] && [ -n "$size" ] && [ "$size" -gt 100000 ] 2>/dev/null; then
            ok=$((ok + 1))
            [ $ok -ge 2 ] && return 0
        fi
        try=$((try + 1))
    done
    return 1
}

SCRIPT_FILES=(
    "xy_ailg.sh"
    "xy_utils.sh"
    "xy_sync.sh"
)

# 下载脚本
utils_success=0
download_success=0
sync_success=0

PREFERRED_BASE=""   # 记住上次成功的源，后续文件优先命中，避免重复试死源

download_file() {
    local file=$1
    local success=1

    # 上次成功的源排最前，其余按 BASE_URLS 原顺序
    local urls=()
    [ -n "$PREFERRED_BASE" ] && urls+=("$PREFERRED_BASE")
    local b
    for b in "${BASE_URLS[@]}"; do
        [ "$b" = "$PREFERRED_BASE" ] || urls+=("$b")
    done

    for base_url in "${urls[@]}"; do
        local url="${base_url}/${file}"
        if command -v curl >/dev/null 2>&1; then
            download_cmd="curl -sL --connect-timeout 15 --max-time 120 --speed-time 20 --speed-limit 5120 $url -o ${GBOX_TMP}/${file}"
        else
            download_cmd="wget -qO ${GBOX_TMP}/${file} --timeout=20 --tries=1 $url"
        fi

        INFO "正在下载 ${file}（最多等 120 秒，低于 5KB/s 自动换源）..."
        if eval "$download_cmd"; then
            if [ -s "${GBOX_TMP}/${file}" ]; then
                # 移除UTF-8 BOM
                sed -i '1s/^\xEF\xBB\xBF//' "${GBOX_TMP}/${file}"
                case "$file" in
                    "xy_ailg.sh")
                        if grep -q "fuck_docker" "${GBOX_TMP}/${file}"; then
                            success=0
                            PREFERRED_BASE="$base_url"
                            break
                        fi
                        ;;
                    "xy_utils.sh")
                        if grep -q "setup_colors" "${GBOX_TMP}/${file}"; then
                            success=0
                            PREFERRED_BASE="$base_url"
                            break
                        fi
                        ;;
                    "xy_sync.sh")
                        if grep -q "xy_emby_sync" "${GBOX_TMP}/${file}"; then
                            success=0
                            PREFERRED_BASE="$base_url"
                            break
                        fi
                        ;;
                esac
            fi
            [ $success -eq 1 ] && rm -f "${GBOX_TMP}/${file}"
        else
            WARN "从 ${url} 下载失败,尝试其他源..."
        fi
    done
    
    return $success
}

# 本地模式：如果本脚本同目录下已有 scripts/*.sh，直接使用，无需联网下载
SELF_DIR=""
LOCAL_MODE=0
# 仅在脚本以真实文件形式存在时才探测本地目录（bash -c "curl ..." 时 BASH_SOURCE 为空）
if [ -n "${BASH_SOURCE[0]:-}" ] && [ -f "${BASH_SOURCE[0]}" ]; then
    SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)"
fi
if [ -n "$SELF_DIR" ] && [ -s "${SELF_DIR}/scripts/xy_ailg.sh" ] && [ -s "${SELF_DIR}/scripts/xy_utils.sh" ] && [ -s "${SELF_DIR}/scripts/xy_sync.sh" ]; then
    LOCAL_MODE=1
fi

if [ $LOCAL_MODE -eq 1 ]; then
    INFO "检测到本地脚本目录，跳过下载：${SELF_DIR}/scripts"
    trap - EXIT INT TERM
    chmod +x "${SELF_DIR}/scripts/"*.sh 2>/dev/null
    exec bash "${SELF_DIR}/scripts/xy_ailg.sh" "$@"
fi

# ——— 决定脚本下载源顺序 ———
# 先实测 GitHub 直连；能通就直接用，不通再询问是否走加速站
pick_source() {
    # 用户手动指定，完全尊重，不探测
    if [ -n "${XY_INSTALL_BASE:-}" ]; then
        BASE_URLS=("${XY_INSTALL_BASE}" "${_ACCEL_URLS[@]}" "${_raw_base}")
        INFO "使用指定的下载源：${XY_INSTALL_BASE}"
        export GBOX_GH_DIRECT=0
        return
    fi

    INFO "正在检测 GitHub 直连（实测下载脚本，最多约 45 秒）……"
    if probe_http "$_gh_probe"; then
        INFO "GitHub 直连可用，跳过加速站"
        BASE_URLS=("${_raw_base}" "${_ACCEL_URLS[@]}")
        export GBOX_GH_DIRECT=1
        return
    fi

    WARN "GitHub 直连不可用"
    local ans=""
    if [ -t 0 ]; then
        read -erp "$(printf '%b' "${Green}是否启用 GitHub 加速站下载脚本？[Y/n]${Font} ")" ans
        echo ""
    else
        # 非交互时也接受输入，3 秒内无输入则默认启用加速
        read -t 3 ans 2>/dev/null || true
    fi
    [ -z "$ans" ] && ans="Y"

    if [[ "$ans" == [Nn] ]]; then
        WARN "按直连优先尝试；失败会自动回退到加速站"
        BASE_URLS=("${_raw_base}" "${_ACCEL_URLS[@]}")
    else
        INFO "已启用 GitHub 加速站"
        BASE_URLS=("${_ACCEL_URLS[@]}" "${_raw_base}")
    fi
    export GBOX_GH_DIRECT=0
}

pick_source

# 下载所有脚本
INFO "正在初始化，请稍后..."
for file in "${SCRIPT_FILES[@]}"; do
    if download_file "$file"; then
        case "$file" in
            "xy_ailg.sh") download_success=1 ;;
            "xy_utils.sh") utils_success=1 ;;
            "xy_sync.sh") sync_success=1 ;;
        esac
    fi
done

if [ $download_success -eq 1 ] && [ $utils_success -eq 1 ] && [ $sync_success -eq 1 ]; then
    # 添加执行权限
    
    chmod +x ${GBOX_TMP}/xy_ailg.sh
    chmod +x ${GBOX_TMP}/xy_utils.sh
    chmod +x ${GBOX_TMP}/xy_sync.sh
    
    # 执行主脚本
    INFO "初始化完成..."
    bash ${GBOX_TMP}/xy_ailg.sh "$@"
    
else
    ERROR "脚本下载失败,请检查网络连接后重试!"
    [ $download_success -eq 0 ] && ERROR "主脚本下载失败"
    [ $utils_success -eq 0 ] && ERROR "工具脚本下载失败"
    [ $sync_success -eq 0 ] && ERROR "同步脚本下载失败"
    exit 1
fi 