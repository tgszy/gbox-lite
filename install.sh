#!/bin/bash
# shellcheck shell=bash
# shellcheck disable=SC2068
# ——————————————————————————————————————————————————————————————————————————————————
# Copyright (c) 2025 AI老G <https://space.bilibili.com/252166818>
#
# Fork 维护：TGszy <https://github.com/tgszy/gbox-lite>
#
# 本项目基于 AI老G 的 G-Box 安装脚本裁剪而来，不是重写，也不是替代品：
# 调度逻辑、镜像、资源全部沿用上游，本仓库只改动脚本本身。
#
# 精简范围：仅保留 Emby 相关功能（安装编排、镜像速装、镜像扩容、挂载维护），
# 已移除 Jellyfin、夸克分享、PikPak、sun-panel 等无关模块。
#
# 上游原作者不保证脚本适用每个人的环境，请勿用于商业用途；
# 喜欢上游脚本可以请原作者喝咖啡：https://ailg.ggbond.org/3q.jpg
# ——————————————————————————————————————————————————————————————————————————————————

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
# 每个 install.sh 进程用独占子目录：下载落点固定写成 ${GBOX_TMP}/xy_ailg.sh 时，
# 同一台机器上开两个终端同时安装会互相截断对方下到一半的文件，校验直接判"内容不对"
GBOX_TMP="${GBOX_TMP}/.gbx_install_$$"
if ! mkdir -p "$GBOX_TMP" 2>/dev/null; then
    echo "[ERROR] 无法创建临时工作目录：$GBOX_TMP" >&2
    exit 1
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

# 清理函数：GBOX_TMP 已是本进程独占的子目录，整目录删掉即可，
# 不必再逐个列文件名（枚举法漏一个就留垃圾，也会误删别人的文件）
cleanup() {
    [ -n "$GBOX_TMP" ] && [ -d "$GBOX_TMP" ] && rm -rf "$GBOX_TMP" >/dev/null 2>&1
}

# 注册退出清理
trap cleanup EXIT INT TERM

# ————————————————————————————————————————————————————————————————————————————
# 分发源
# ————————————————————————————————————————————————————————————————————————————
_repo_raw="https://raw.githubusercontent.com/${GH_OWNER}/${GH_REPO}/${GH_BRANCH}"
_raw_base="${_repo_raw}/scripts"
_gh_probe="${_raw_base}/xy_ailg.sh"
# 传给 xy_utils.sh 的 check_github_direct，让两处探测用同一个目标、同一套判据
export GBOX_PROBE_URL="$_gh_probe"

# v0.1.17：逐个拉完整 194KB 实测三遍后留下能用的，按速度排序
#   gh-proxy.com    130 KB/s  3/3
#   ghfast.top       78 KB/s  3/3
#   hk.gh-proxy.com  55 KB/s  3/3
#   tvv.tw           48 KB/s  3/3
#   ghproxy.net      32 KB/s  3/3
# 被淘汰的：github.tbedu.top（0 字节，完全不通）、ghproxy.cfd（返回 77KB 的 HTML 劫持页）、
#           ghproxy.link（1.5KB 错误页）、gh.con.sh（48 字节）、ghps.cc / gh.llkk.cc / github.moeyy.xyz（503）
GH_ACCELS=(
    "https://gh-proxy.com"
    "https://ghfast.top"
    "https://hk.gh-proxy.com"
    "https://tvv.tw"
    "https://ghproxy.net"
)

SCRIPT_FILES=(
    "xy_ailg.sh"
    "xy_utils.sh"
    "xy_sync.sh"
    "share_resources.sh"
    "gbox_panel.py"
)

# 网络检测结论
DOCKER_HUB_OK=0
GITHUB_OK=0
GH_BASE=""            # 实际用于下载的 scripts 前缀
GH_PROXY_VALUE="https://"   # 写进 gh_proxy.txt 的值

# 局域网 / 本机代理：让脚本下载也走它。
# 实测（NAS + v2raya 20171）：同一条 GitHub raw，走代理 0.6s，直连 8.6s，差 14 倍。
# 来源优先级：GBOX_LAN_PROXY > 现有 http_proxy 环境变量 > 已装 G-Box 的 proxy.txt
LAN_PROXY=""
_detect_lan_proxy() {
    local p d
    if [ -n "${GBOX_LAN_PROXY:-}" ]; then LAN_PROXY="${GBOX_LAN_PROXY}"; return 0; fi
    for p in "${https_proxy:-}" "${http_proxy:-}" "${HTTPS_PROXY:-}" "${HTTP_PROXY:-}"; do
        if [ -n "$p" ]; then LAN_PROXY="$p"; return 0; fi
    done
    for d in "${GBOX_CFG_DIR:-}" /vol1/1000/xiaoya/gbox "${HOME}/xiaoya/gbox" /volume1/docker/xiaoya/gbox; do
        if [ -n "$d" ] && [ -s "${d}/proxy.txt" ]; then
            LAN_PROXY=$(head -n1 "${d}/proxy.txt" 2>/dev/null | tr -d ' \r\n')
            [ -n "$LAN_PROXY" ] && return 0
        fi
    done
    LAN_PROXY=""
    return 1
}

# 源标识 → 实际 URL 前缀 / 要用的代理
#   D  直连（--noproxy '*'）       → $_raw_base
#   P  走局域网代理（-x $LAN_PROXY）→ $_raw_base
#   http(s)://…  加速站前缀，也可能是 XY_INSTALL_BASE 给的完整前缀
# 一律显式给 --noproxy 或 -x，不让宿主 shell 里的 http_proxy 悄悄污染测速结果。
_src_url() {
    local s="${1%/}"
    case "$s" in
        D|P) echo "$_raw_base" ;;
        *raw.githubusercontent.com*) echo "$s" ;;
        *) echo "${s}/${_raw_base}" ;;
    esac
}
_src_proxy() {
    [ "$1" = "P" ] && echo "$LAN_PROXY"
}
_src_label() {
    case "$1" in
        D) echo "直连" ;;
        P) echo "局域网代理 ${LAN_PROXY}" ;;
        *) echo "$1" ;;
    esac
}

# ————————————————————————————————————————————————————————————————————————————
# 显示工具
# ————————————————————————————————————————————————————————————————————————————
_fmt_size() {
    local b="${1:-0}"
    if [ "$b" -ge 1048576 ] 2>/dev/null; then
        awk -v b="$b" 'BEGIN{printf "%.1fMB", b/1048576}'
    elif [ "$b" -ge 1024 ] 2>/dev/null; then
        awk -v b="$b" 'BEGIN{printf "%.1fKB", b/1024}'
    else
        printf '%sB' "$b"
    fi
}

# 单行转轮 + 覆盖刷新（\r + 清行），不依赖中文宽度
_spin_line() {
    printf "\r\033[2K  %s %s" "$1" "$2"
}
_clear_line() {
    printf "\r\033[2K"
}

# ————————————————————————————————————————————————————————————————————————————
# 网络探测
# ————————————————————————————————————————————————————————————————————————————

# Docker Hub：401 是未认证的正常响应，同样代表可达
# 只探一次：Docker Hub 通不通不影响脚本下载，多试几次纯属浪费启动时间
probe_dockerhub() {
    local code
    code=$(curl -s -o /dev/null -w '%{http_code}' \
        --connect-timeout 4 --max-time 6 \
        "https://registry-1.docker.io/v2/" 2>/dev/null)
    case "$code" in
        200|401) return 0 ;;
    esac
    return 1
}

# GitHub：单次 10 秒内把真实脚本拉到 >100KB 才算通，最多试 2 次，一次成就认定直连可用
# 只认 200；301/302 常是被劫持或运营商插页
# 注意这里只判码和体积、不判内容（真的解析内容成本太高），
# 万一劫持页正好压过 100KB 被放行，下载阶段的 # EOF: 标记校验会把它拦下来并换源
probe_github() {
    local try=1 out code size
    while [ $try -le 2 ]; do
        out=$(curl -s -o /dev/null -w '%{http_code}|%{size_download}' \
            --connect-timeout 5 --max-time 10 "$_gh_probe" 2>/dev/null)
        code="${out%%|*}"
        size="${out##*|}"
        if [ "$code" = "200" ] && [ -n "$size" ] && [ "$size" -gt 100000 ] 2>/dev/null; then
            return 0                        # 一次成即认定直连可用
        fi
        try=$((try + 1))
    done
    return 1
}

# 并行探测两项，过程中显示转轮与已用时间，结束后输出结论表
net_check() {
    echo ""
    echo -e "${INFO} 第一步：检测本地网络环境"
    echo ""

    local hubf="${GBOX_TMP}/.gbx_hub_$$"
    local ghf="${GBOX_TMP}/.gbx_gh_$$"
    rm -f "$hubf" "$ghf"

    ( probe_dockerhub && : > "$hubf" ) &
    local p1=$!
    ( probe_github   && : > "$ghf"  ) &
    local p2=$!

    local start=$SECONDS i=0
    local frames=('|' '/' '-' '\')
    while kill -0 $p1 2>/dev/null || kill -0 $p2 2>/dev/null; do
        local s1="…" s2="…"
        [ -f "$hubf" ] && s1="完成"
        [ -f "$ghf" ]  && s2="完成"
        _spin_line "${frames[$((i % 4))]}" "正在探测  Docker Hub:${s1}   GitHub:${s2}   （已用 $((SECONDS - start))s）"
        i=$((i + 1))
        sleep 0.25
    done
    wait $p1 $p2 2>/dev/null

    [ -f "$hubf" ] && DOCKER_HUB_OK=1
    [ -f "$ghf" ]  && GITHUB_OK=1
    rm -f "$hubf" "$ghf"

    _clear_line
    local cost=$((SECONDS - start))
    if [ $DOCKER_HUB_OK -eq 1 ]; then
        echo -e "  ${Green}✔${Font} Docker Hub   ${Green}直连可用${Font}"
    else
        echo -e "  ${Red}✘${Font} Docker Hub   ${Red}直连不通${Font}"
    fi
    if [ $GITHUB_OK -eq 1 ]; then
        echo -e "  ${Green}✔${Font} GitHub       ${Green}直连可用${Font}"
    else
        echo -e "  ${Red}✘${Font} GitHub       ${Red}直连不通${Font}"
    fi
    echo -e "  ${Font}检测用时 ${cost}s${Font}"
    echo ""
}

# ————————————————————————————————————————————————————————————————————————————
# Docker 镜像加速源
# ————————————————————————————————————————————————————————————————————————————
# v0.1.12：精简为用户实测可用的 5 个（原来 10 个里一半已失效，白等测速）
DOCKER_MIRRORS=(
    # 顺序按「失败越快越靠前」排，慢站排中间会让前面全挂时白等十几秒
    "docker.1panel.live"     # 200/1609B，直出 OCI index；唯一拉完过 405MB 的
    "docker.adysec.com"      # 200/1609B，但 /v2/ 会超时（所以判据才改成探清单）
    "docker.1ms.run"         # 401，走 token 认证；上游常 toomanyrequests
    "docker.m.daocloud.io"   # 401，走 token 认证
)
# 已移除 docker.imgdb.de：清单探测时好时坏（000/15s、000/6s、200/7s），
# 失败代价最大，收益不优于前两个（v0.1.20）
# 判活用的 Accept 头：一次声明 docker v2 / OCI index / manifest list 三种类型，
# 免得源按默认类型回 404 被误判（v0.1.20）
DOCKER_MIRROR_ACCEPT="application/vnd.docker.distribution.manifest.v2+json,application/vnd.oci.image.index.v1+json,application/vnd.docker.distribution.manifest.list.v2+json"

# 找现有的 G-Box / alist 配置目录（与原版 get_config_path 的默认值保持一致）
detect_config_dir() {
    local c="" name
    if command -v docker >/dev/null 2>&1; then
        while IFS= read -r name; do
            case "$name" in
                g-box|alist*|xiaoya*|*-ailg*)
                    c=$(docker inspect "$name" --format '{{range .Mounts}}{{if eq .Destination "/data"}}{{.Source}}{{end}}{{end}}' 2>/dev/null)
                    [ -n "$c" ] && break
                    ;;
            esac
        done < <(docker ps -a --format '{{.Names}}' 2>/dev/null)
    fi
    [ -z "$c" ] && c="/etc/xiaoya"
    printf '%s' "$c"
}

setup_docker_mirrors() {
    local cfg mfile
    cfg=$(detect_config_dir)
    mfile="${cfg}/docker_mirrors.txt"

    if [ -s "$mfile" ]; then
        INFO "已有镜像代理配置，直接复用：${mfile}"
        sed 's/^/      /' "$mfile"
        echo ""
        return 0
    fi

    echo -e "${INFO} Docker Hub 直连不通，开始测速镜像源（共 ${#DOCKER_MIRRORS[@]} 个）"
    echo -e "      ${Font}这一步只影响后面拉 Emby 镜像，脚本本身照常使用${Font}"
    echo ""

    local tmpd="${GBOX_TMP}/.gbx_mir_$$"
    rm -rf "$tmpd"
    mkdir -p "$tmpd"

    local pids=() m
    for m in "${DOCKER_MIRRORS[@]}"; do
        (
            local out code t
            out=$(curl -s -o /dev/null -w '%{http_code}|%{time_total}' \
                -H "Accept: ${DOCKER_MIRROR_ACCEPT}" \
                --connect-timeout 4 --max-time 10 \
                "https://${m}/v2/library/hello-world/manifests/latest" 2>/dev/null) || exit 1
            code="${out%%|*}"
            t="${out##*|}"
            [ -z "$t" ] && exit 1
            # 200 直接给清单，401 要 token（docker 会自己走）——都算活；
            # 302/403/404/000 都不可用，hub.rat.dev 就是 302 假活的典型
            case "$code" in
                200|401) ;;
                *) exit 1 ;;
            esac
            awk -v t="$t" 'BEGIN{ if (t+0 <= 0) exit 1 }' || exit 1
            printf '%s %s\n' "$t" "$m" > "${tmpd}/$(printf '%s' "$m" | tr '/.:' '___')"
        ) &
        pids+=($!)
    done

    local start=$SECONDS i=0 frames=('|' '/' '-' '\')
    while :; do
        local running=0 p
        for p in "${pids[@]}"; do
            kill -0 "$p" 2>/dev/null && running=$((running + 1))
        done
        [ $running -eq 0 ] && break
        _spin_line "${frames[$((i % 4))]}" "镜像源并行测速中…… 剩余 ${running} 个（已用 $((SECONDS - start))s）"
        i=$((i + 1))
        sleep 0.2
    done
    wait 2>/dev/null
    _clear_line

    local ranked=""
    ranked=$(cat "${tmpd}"/* 2>/dev/null | sort -n | awk '{print $2}')
    rm -rf "$tmpd"

    if [ -z "$ranked" ]; then
        WARN "所有镜像源均不可达，保持直连"
        echo ""
        return 1
    fi

    echo -e "  ${Font}可达源（按响应速度排序）：${Font}"
    echo "$ranked" | head -n 5 | nl -w4 -s'. ' | sed 's/^/  /'
    echo ""

    # 前两名做真实拉取验证；没有 docker 环境时按速度直接取
    # 串行验证最坏 3×60s=180s 且卡在下载脚本之前，改成前 3 名并行、各自 20 秒封顶
    local picked=()
    if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
        echo -e "${INFO} 正在做真实拉取验证（前 3 名并行，最多 20 秒）"
        local -a cand=() vpids=() p
        local m
        while IFS= read -r m; do
            [ -z "$m" ] && continue
            cand+=("$m")
            [ ${#cand[@]} -ge 3 ] && break
        done <<< "$ranked"

        local vtmp="${GBOX_TMP}/.gbx_vrf_$$"
        rm -rf "$vtmp"; mkdir -p "$vtmp"
        for m in "${cand[@]}"; do
            (
                if timeout 20 docker pull "${m}/library/hello-world:latest" >/dev/null 2>&1; then
                    : > "${vtmp}/$(printf '%s' "$m" | tr '/.:' '___')"
                fi
            ) &
            vpids+=($!)
        done

        local vstart=$SECONDS vi=0 vframes=('|' '/' '-' '\')
        while :; do
            local running=0
            for p in "${vpids[@]}"; do
                kill -0 "$p" 2>/dev/null && running=$((running + 1))
            done
            [ $running -eq 0 ] && break
            _spin_line "${vframes[$((vi % 4))]}" "拉取验证中…… 剩余 ${running} 个（已用 $((SECONDS - vstart))s）"
            vi=$((vi + 1))
            sleep 0.2
        done
        wait 2>/dev/null
        _clear_line

        for m in "${cand[@]}"; do
            if [ -f "${vtmp}/$(printf '%s' "$m" | tr '/.:' '___')" ]; then
                picked+=("$m")
                [ ${#picked[@]} -ge 2 ] && break
            fi
        done
        # 每个候选源都拉过 hello-world，只删入选的那个会让未入选源留下垃圾镜像
        # （镜像一旦拉到本地就跟"选没选中"无关了），所以这里统一清一遍
        for m in "${cand[@]}"; do
            docker rmi "${m}/library/hello-world:latest" >/dev/null 2>&1
        done
        rm -rf "$vtmp"
    else
        while IFS= read -r m; do
            [ -z "$m" ] && continue
            picked+=("$m")
            [ ${#picked[@]} -ge 2 ] && break
        done <<< "$ranked"
        WARN "当前环境没有可用的 docker，跳过拉取验证，按响应速度选取"
    fi

    if [ ${#picked[@]} -eq 0 ]; then
        WARN "候选源均未通过拉取验证，保持直连"
        echo ""
        return 1
    fi

    if ! mkdir -p "$cfg" 2>/dev/null; then
        WARN "无法创建配置目录 ${cfg}（权限不足），跳过镜像加速配置"
        echo ""
        return 1
    fi
    if ! printf '%s\n' "${picked[@]}" > "$mfile" 2>/dev/null; then
        WARN "写入 ${mfile} 失败，跳过镜像加速配置"
        echo ""
        return 1
    fi
    INFO "已写入镜像代理 → ${mfile}"
    sed 's/^/      /' "$mfile" 2>/dev/null
    echo ""
    return 0
}

# ————————————————————————————————————————————————————————————————————————————
# GitHub 加速站
# ————————————————————————————————————————————————————————————————————————————
# 加速站缓存：上次探测可用的站记下来，下次优先直接试它，省掉 30-40 秒全量探测
_accel_cache_file() {
    printf '%s/gh_accel.txt' "$(detect_config_dir)"
}

# 测某源的下载吞吐（字节/秒）。prefix 为空 = 直连。
# 只判断"通不通"是不够的：实测 GitHub 直连能通，但吞吐只有 30~240 KB/s，
# 三个脚本共 300 KB 就要等十几秒甚至更久；加速站往往快一个数量级。
# 局限：Range 只取前 64KB 算速度，不校验内容是不是脚本（劫持页也可能 200 且很快）。
# 选错了不影响正确性 —— _dl_verify 的 # EOF: 标记会拦住并换源，代价是多跑一轮。
_gh_probe_speed() {   # $1=源标识（D/P/加速站前缀）  $2=代理（可空）
    local prefix="$1" px="$2" url out code sp
    url="$(_src_url "$prefix")/xy_utils.sh"
    # 取前 64 KB 测吞吐，比拉完整文件快得多；不支持 Range 的站回 200 也能算
    # 8 秒拉 64KB = 至少 8KB/s，低于这个门槛的站本来就会被淘汰，
    # 给到 15 秒只会让一个卡住的站把整轮并行拖满
    if [ -n "$px" ]; then
        # 走代理：必须把 no_proxy 清空。宿主 no_proxy 里只要有 127.0.0.1 或 192.168.*，
        # curl 就直接跳过 -x 指定的代理去裸连，测出来的其实是直连速度
        # （实测踩过：一个根本不存在的代理也被测出 157 KB/s）
        out=$(no_proxy= NO_PROXY= curl -sL -o /dev/null -r 0-65535 \
            -w '%{http_code}|%{speed_download}' \
            --connect-timeout 5 --max-time 8 -x "$px" "$url" 2>/dev/null)
    else
        # 直连：同样显式 --noproxy '*'，不让宿主代理变量污染结论
        out=$(curl -sL -o /dev/null -r 0-65535 -w '%{http_code}|%{speed_download}' \
            --connect-timeout 5 --max-time 8 --noproxy '*' "$url" 2>/dev/null)
    fi
    code="${out%%|*}"
    sp="${out##*|}"
    case "$code" in
        200|206) ;;
        *) echo 0; return 0 ;;
    esac
    awk -v v="$sp" 'BEGIN{ printf "%d", (v+0) }'
}

setup_gh_base() {
    echo -e "  ${Font}第三步：确定脚本下载源${Font}"

    # ── 加速站缓存：只作快速通道，仍要过吞吐门槛 ───────────────────
    local cfile cached
    cfile=$(_accel_cache_file)
    if [ -s "$cfile" ]; then
        cached=$(head -n1 "$cfile" 2>/dev/null | tr -d '\r')
        if [ -n "$cached" ]; then
            local cs
            cs=$(_gh_probe_speed "${cached}")
            if [ "${cs:-0}" -ge 100000 ]; then
                GH_BASE="${cached%/}"
                GH_PROXY_VALUE="${cached}/"
                echo -e "  ${Green}✔${Font} 复用上次记录的加速站：${cached}（$((cs / 1024)) KB/s）"
                echo ""
                return 0
            fi
            WARN "上次记录的 ${cached} 本次偏慢或不可用，重新并行测速"
        fi
    fi

    # ── 直连 + 三个加速站，四路并行比吞吐，一次拿全再选最快 ──────────
    # 串行测会叠加等待（最坏 4×15s），并行只需最慢那一路的时间。
    local tmpd="${GBOX_TMP}/.gbx_accel_$$"
    rm -rf "$tmpd"
    mkdir -p "$tmpd"

    (
        local sp
        sp=$(_gh_probe_speed D)
        [ "${sp:-0}" -ge 20000 ] || exit 1
        printf '%s D\n' "$sp" > "${tmpd}/_direct_src"
    ) &
    local pids=($!)

    # 有代理就多测一路。代理往往比任何公共加速站都快，测出来才敢用。
    if [ -n "$LAN_PROXY" ]; then
        (
            local sp
            sp=$(_gh_probe_speed P "$LAN_PROXY")
            [ "${sp:-0}" -ge 20000 ] || exit 1
            printf '%s P\n' "$sp" > "${tmpd}/_proxy_src"
        ) &
        pids+=($!)
    fi

    local a
    for a in "${GH_ACCELS[@]}"; do
        (
            local sp
            sp=$(_gh_probe_speed "$a")
            [ "${sp:-0}" -ge 20000 ] || exit 1
            printf '%s %s\n' "$sp" "$a" > "${tmpd}/$(printf '%s' "$a" | tr '/.:' '___')"
        ) &
        pids+=($!)
    done

    local start=$SECONDS i=0 frames=('|' '/' '-' '\')
    while :; do
        local running=0 p
        for p in "${pids[@]}"; do
            kill -0 "$p" 2>/dev/null && running=$((running + 1))
        done
        [ $running -eq 0 ] && break
        _spin_line "${frames[$((i % 4))]}" "并行比吞吐：直连 + ${#GH_ACCELS[@]} 个加速站…… 剩余 ${running} 个（已用 $((SECONDS - start))s）"
        i=$((i + 1))
        sleep 0.2
    done
    wait 2>/dev/null
    _clear_line

    local ranked
    ranked=$(cat "${tmpd}"/* 2>/dev/null | sort -rn)
    rm -rf "$tmpd"

    if [ -z "$ranked" ]; then
        GH_BASE="$_raw_base"
        GH_PROXY_VALUE=""
        WARN "直连与加速站均不可用，仍会逐个尝试"
        echo ""
        return 1
    fi

    local best_speed best_src all_list
    best_speed=$(printf '%s\n' "$ranked" | head -n1 | awk '{print $1}')
    best_src=$(printf '%s\n' "$ranked" | head -n1 | awk '{print $2}')
    [ -z "$best_speed" ] && best_speed=0

    # 其余可用源做成备选列表，下载失败时自动换
    local alt_list=""
    all_list=$(printf '%s\n' "$ranked" | tail -n +2 | awk '{print $2}')
    while IFS= read -r _al; do
        [ -z "$_al" ] && continue
        alt_list="${alt_list}$(_src_label "$_al")  "
    done <<< "$all_list"

    if [ "$best_src" = "D" ]; then
        GH_BASE="D"
        GH_PROXY_VALUE="https://"
        GITHUB_OK=1
        echo -e "  ${Green}✔${Font} 直连最快（$((best_speed / 1024)) KB/s），直接下载"
        [ -n "$alt_list" ] && echo -e "     备选：${alt_list} "
        echo ""
        return 0
    fi

    if [ "$best_src" = "P" ]; then
        GH_BASE="P"
        GH_PROXY_VALUE="https://"
        GITHUB_OK=1
        echo -e "  ${Green}✔${Font} 局域网代理最快（$((best_speed / 1024)) KB/s）：${LAN_PROXY}"
        [ -n "$alt_list" ] && echo -e "     备选：${alt_list} "
        echo ""
        return 0
    fi

    echo -e "  ${Green}✔${Font} 采用加速站：${best_src}（$((best_speed / 1024)) KB/s）"
    [ -n "$alt_list" ] && echo -e "     备选：${alt_list} "
    GH_BASE="${best_src%/}"
    GH_PROXY_VALUE="${best_src%/}/"

    if printf '%s\n' "$best_src" > "$cfile" 2>/dev/null; then
        echo -e "     已记录到 ${cfile}"
    fi
    echo ""
    return 0
}
# ————————————————————————————————————————————————————————————————————————————
# 带进度下载
# ————————————————————————————————————————————————————————————————————————————
# 取远端文件总大小：Content-Length 或 Content-Range 的 total，取所有响应里的最大值
# ————————————————————————————————————————————————————————————————————————————
# 并行下载（v0.1.16）
#
# 原来 5 个文件串行，每个文件各自从头轮询 4 个源，最坏要等 5×(15s connect)。
# 改成：一轮并行下完所有待下文件，失败的整体换下一个源再并行一轮。
# 换源粒度从"每个文件"提升到"整轮"，轮数最多等于源个数。
# 超时也不再一刀切 180s，按文件大小给预算。
# ————————————————————————————————————————————————————————————————————————————

# 单文件下载（并行用，不打进度）
_dl_quiet() {   # $1=url $2=输出 $3=超时 $4=代理(可空)
    local url="$1" out="$2" mt="$3" px="$4"
    local rc=0
    : > "$out" 2>/dev/null
    if [ -n "$px" ]; then
        # 同 _gh_probe_speed：清空 no_proxy，确保真的走代理
        # -f：4xx/5xx 直接判失败，别把错误页当脚本下下来
        no_proxy= NO_PROXY= curl -fsL --connect-timeout 10 --max-time "$mt" \
            --retry 1 --retry-delay 1 --retry-connrefused \
            --speed-time 20 --speed-limit 8192 -x "$px" \
            -o "$out" "$url" 2>/dev/null || rc=$?
    else
        curl -fsL --connect-timeout 10 --max-time "$mt" \
            --retry 1 --retry-delay 1 --retry-connrefused \
            --speed-time 20 --speed-limit 8192 --noproxy '*' \
            -o "$out" "$url" 2>/dev/null || rc=$?
    fi
    # 退出码落盘：调用方在后台子 shell 里跑，拿不到 $?，只能靠这个文件
    echo "$rc" > "${out}.rc" 2>/dev/null
    return $rc
}

# 按文件大小给下载超时预算
_dl_maxtime() {
    case "$1" in
        xy_ailg.sh)  echo 150 ;;
        xy_utils.sh) echo 120 ;;
        xy_sync.sh)  echo 60 ;;
        *)           echo 45 ;;
    esac
}

# 内容校验：光有大小不算，得下到真东西
# 两道关：① curl 退出码必须为 0（-f 之后 4xx/5xx 也会失败）
#        ② 文件末尾必须带 EOF:<文件名> 标记 —— 截断文件、代理劫持页、CDN 旧版全部过不了
_dl_verify() {
    local file="$1" f="$2"
    [ -s "$f" ] || return 1
    if [ -f "${f}.rc" ]; then
        [ "$(cat "${f}.rc" 2>/dev/null)" = "0" ] || return 1
    fi
    # 去 BOM：不用 `sed -i '1s/^\xEF\xBB\xBF//'` —— BSD/macOS 的 sed 不认 \x 转义，
    # 且 -i 后必须跟备份后缀，写法一换就静默失效。od 探测 + tail 截断跨平台一致
    if [ "$(head -c 3 "$f" 2>/dev/null | od -An -tx1 | tr -d ' \n')" = "efbbbf" ]; then
        tail -c +4 "$f" > "${f}.nobom" 2>/dev/null && mv -f "${f}.nobom" "$f"
    fi
    tail -c 300 "$f" 2>/dev/null | grep -q "EOF:${file}" || return 1
    case "$file" in
        "xy_ailg.sh")         grep -q "fuck_docker" "$f" ;;
        "xy_utils.sh")        grep -q "setup_colors" "$f" ;;
        "xy_sync.sh")         grep -q "xy_emby_sync" "$f" ;;
        "share_resources.sh") grep -q "select_share_resources" "$f" ;;
        "gbox_panel.py")      grep -q "X-ACCESS-TOKEN" "$f" ;;
        *)                    return 0 ;;
    esac
}

# 一轮并行下载：$1=源前缀，其余=待下文件
_dl_round() {
    local src="$1"; shift
    local -a files=("$@")
    [ ${#files[@]} -eq 0 ] && return 0

    local base px
    base=$(_src_url "$src")
    px=$(_src_proxy "$src")

    local -a pids=()
    local f
    for f in "${files[@]}"; do
        ( _dl_quiet "${base}/${f}" "${GBOX_TMP}/${f}" "$(_dl_maxtime "$f")" "$px" ) &
        pids+=($!)
    done

    local start=$SECONDS i=0 frames=('|' '/' '-' '\') total p running
    while :; do
        running=0
        for p in "${pids[@]}"; do
            kill -0 "$p" 2>/dev/null && running=$((running + 1))
        done
        [ $running -eq 0 ] && break
        total=0
        for f in "${files[@]}"; do
            local sz
            sz=$(stat -c%s "${GBOX_TMP}/${f}" 2>/dev/null)
            total=$((total + ${sz:-0}))
        done
        _spin_line "${frames[$((i % 4))]}" "并行下载 ${#files[@]} 个文件…… 已收 $(_fmt_size "$total")（已用 $((SECONDS - start))s）"
        i=$((i + 1))
        sleep 0.2
    done
    wait 2>/dev/null
    _clear_line
}

# ————————————————————————————————————————————————————————————————————————————
# 本地模式
# ————————————————————————————————————————————————————————————————————————————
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

# ————————————————————————————————————————————————————————————————————————————
# 主流程
# ————————————————————————————————————————————————————————————————————————————

# 手动指定下载源时，跳过全部网络探测
if [ -n "${XY_INSTALL_BASE:-}" ]; then
    INFO "使用指定的下载源：${XY_INSTALL_BASE}"
    GH_BASE="${XY_INSTALL_BASE%/}"
    GH_PROXY_VALUE="https://"
    DOCKER_HUB_OK=1
    GITHUB_OK=1
else
    _detect_lan_proxy && echo -e "  ${Font}检测到局域网代理：${LAN_PROXY}（参与测速）${Font}"
    net_check
    if [ "${GBOX_NO_ACCEL:-}" = "1" ]; then
        WARN "已设置 GBOX_NO_ACCEL=1，跳过全部加速配置，强制直连"
        GH_BASE="$_raw_base"
        GH_PROXY_VALUE="https://"
        echo ""
    else
        # Docker 镜像源不在这里配：它只影响后面拉 Emby 镜像，跟下脚本无关，
        # 原来排在下载之前，Docker Hub 不通时要白等两三分钟才看到菜单。
        setup_gh_base
    fi
fi

# 下载全部脚本，失败自动换源
BASE_URLS=()
[ -n "$GH_BASE" ] && BASE_URLS+=("$GH_BASE")
for a in "${GH_ACCELS[@]}"; do
    [ "${a%/}" = "${GH_BASE%/}" ] || BASE_URLS+=("$a")
done
[ "$GH_BASE" = "D" ] || [ "$GH_BASE" = "P" ] || BASE_URLS+=("D")

echo -e "${INFO} 第四步：下载脚本"
echo ""

remaining=("${SCRIPT_FILES[@]}")
dl_round=0
for base in "${BASE_URLS[@]}"; do
    [ ${#remaining[@]} -eq 0 ] && break
    dl_round=$((dl_round + 1))
    if [ $dl_round -gt 1 ]; then
        echo -e "  ${Yellow}换源重试（第 ${dl_round} 轮）：$(_src_label "$base")${Font}"
    fi
    _dl_round "$base" "${remaining[@]}"

    next=()
    for f in "${remaining[@]}"; do
        if _dl_verify "$f" "${GBOX_TMP}/${f}"; then
            _dl_sz=$(stat -c%s "${GBOX_TMP}/${f}" 2>/dev/null)
            echo -e "  ${Green}✔${Font} ${f}  $(_fmt_size "${_dl_sz:-0}")"
        else
            rm -f "${GBOX_TMP}/${f}"
            next+=("$f")
        fi
    done
    remaining=("${next[@]}")
done

for f in "${remaining[@]}"; do
    echo -e "  ${Red}✘${Font} ${f}  所有源均失败"
done
echo ""

download_success=0; utils_success=0; sync_success=0
[ -s "${GBOX_TMP}/xy_ailg.sh" ] && download_success=1
[ -s "${GBOX_TMP}/xy_utils.sh" ] && utils_success=1
[ -s "${GBOX_TMP}/xy_sync.sh" ] && sync_success=1

if [ $download_success -eq 1 ] && [ $utils_success -eq 1 ] && [ $sync_success -eq 1 ]; then
    chmod +x "${GBOX_TMP}"/xy_ailg.sh "${GBOX_TMP}"/xy_utils.sh "${GBOX_TMP}"/xy_sync.sh "${GBOX_TMP}"/gbox_panel.py 2>/dev/null

    # 主脚本完整性自检：确认下载到的 xy_ailg.sh 带 v0.1.1+ 的短路逻辑
    # raw.githubusercontent 有 CDN 缓存，偶尔会下发旧版，这里提前告知而不是静默重复探测
    if grep -q 'GBOX_NET_READY' "${GBOX_TMP}/xy_ailg.sh" 2>/dev/null; then
        :
    else
        WARN "下载到的主脚本为旧版（缺少网络检测短路），本次会再探测一遍网络"
    fi

    # Docker 镜像源放到这里：脚本已经到手，这一步再慢也不影响使用
    if [ "${GBOX_NO_ACCEL:-}" != "1" ]; then
        if [ $DOCKER_HUB_OK -eq 0 ]; then
            setup_docker_mirrors
        else
            echo -e "${INFO} Docker Hub 直连可用，跳过镜像加速配置"
            echo ""
        fi
    fi

    # 把网络结论交给主脚本，避免它开机再探测一遍
    export GBOX_NET_READY=1
    export GBOX_GH_DIRECT=$GITHUB_OK
    export skip_choose_mirror="Y"
    [ -n "$GH_PROXY_VALUE" ] && export gh_proxy="$GH_PROXY_VALUE"

    echo -e "${INFO} 第五步：启动主程序"
    echo ""
    # 行内变量前缀再传一遍：即使上层 export 因 sudo/子 shell 丢失也能生效
    # 注意这里必须用数组展开：字符串展开成 "gh_proxy=..." 后不会重新解析成赋值，
    # bash 会把它当成命令名去执行，报 "gh_proxy=https://: No such file or directory"
    _ghp_env=()
    [ -n "$GH_PROXY_VALUE" ] && _ghp_env=("gh_proxy=$GH_PROXY_VALUE")
    env GBOX_NET_READY=1 \
        GBOX_GH_DIRECT="$GITHUB_OK" \
        skip_choose_mirror="Y" \
        "${_ghp_env[@]}" \
        bash "${GBOX_TMP}/xy_ailg.sh" "$@"
else
    ERROR "脚本下载失败，所有下载源均不可用"
    echo ""
    echo -e "${Yellow}可以手动指定一个能通的源重试，例如：${Font}"
    echo "  XY_INSTALL_BASE=https://ghfast.top/https://raw.githubusercontent.com/${GH_OWNER}/${GH_REPO}/${GH_BRANCH}/scripts \\"
    echo "    bash install.sh"
    echo ""
    [ $download_success -eq 0 ] && ERROR "主脚本 xy_ailg.sh 下载失败"
    [ $utils_success -eq 0 ]    && ERROR "工具脚本 xy_utils.sh 下载失败"
    [ $sync_success -eq 0 ]     && ERROR "同步脚本 xy_sync.sh 下载失败"
    exit 1
fi