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
        "${GBOX_TMP}/gbox_panel.py"
    )
    
    for file in "${temp_files[@]}"; do
        [ -f "$file" ] && rm -f "$file" > /dev/null 2>&1
    done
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

GH_ACCELS=(
    "https://ghfast.top"
    "https://tvv.tw"
    "https://github.tbedu.top"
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
probe_dockerhub() {
    local try=1 code
    while [ $try -le 2 ]; do
        code=$(curl -s -o /dev/null -w '%{http_code}' \
            --connect-timeout 5 --max-time 9 \
            "https://registry-1.docker.io/v2/" 2>/dev/null)
        case "$code" in
            200|401) return 0 ;;
        esac
        try=$((try + 1))
    done
    return 1
}

# GitHub：15 秒内把真实脚本拉到 >100KB 才算通，3 次里至少 2 次达标
# 只认 200；301/302 常是被劫持或运营商插页
probe_github() {
    local try=1 ok=0 bad=0 out code size
    while [ $try -le 3 ]; do
        out=$(curl -s -o /dev/null -w '%{http_code}|%{size_download}' \
            --connect-timeout 6 --max-time 12 "$_gh_probe" 2>/dev/null)
        code="${out%%|*}"
        size="${out##*|}"
        if [ "$code" = "200" ] && [ -n "$size" ] && [ "$size" -gt 100000 ] 2>/dev/null; then
            ok=$((ok + 1))
            bad=0
            [ $ok -ge 2 ] && return 0      # 两连成 → 直连稳定，立即返回
        else
            ok=0
            bad=$((bad + 1))
            [ $bad -ge 2 ] && return 1     # 两连败 → 判死，不再耗第三次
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
    "docker.1ms.run"
    "hub.rat.dev"
    "fresno.xyz"
    "docker.adysec.com"
    "dockerhub.anzu.vip"
)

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

    echo -e "${INFO} 第二步：Docker Hub 直连不通，开始测速镜像源（共 ${#DOCKER_MIRRORS[@]} 个）"
    echo ""

    local tmpd="${GBOX_TMP}/.gbx_mir_$$"
    rm -rf "$tmpd"
    mkdir -p "$tmpd"

    local pids=() m
    for m in "${DOCKER_MIRRORS[@]}"; do
        (
            local out code t
            out=$(curl -s -o /dev/null -w '%{http_code}|%{time_total}' \
                --head --connect-timeout 4 --max-time 8 \
                "https://${m}/v2/" 2>/dev/null) || exit 1
            code="${out%%|*}"
            t="${out##*|}"
            [ -z "$t" ] && exit 1
            # Docker Registry 活着就会回 200/401/302/403；5xx 和 404 说明这站是坏的
            case "$code" in
                200|401|302|403) ;;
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
    local picked=()
    if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
        echo -e "${INFO} 正在做真实拉取验证（最多测前 3 名）"
        local tries=0
        while IFS= read -r m; do
            [ -z "$m" ] && continue
            [ ${#picked[@]} -ge 2 ] && break
            [ $tries -ge 3 ] && break
            tries=$((tries + 1))
            printf "\r\033[2K  验证 %s ……（第 %d 个）" "$m" "$tries"
            if timeout 60 docker pull "${m}/library/hello-world:latest" >/dev/null 2>&1; then
                picked+=("$m")
                docker rmi "${m}/library/hello-world:latest" >/dev/null 2>&1
            fi
        done <<< "$ranked"
        _clear_line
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
_gh_probe_speed() {
    local prefix="$1" url out code sp
    if [ -z "$prefix" ]; then
        url="${_raw_base}/xy_utils.sh"
    else
        url="${prefix}/${_raw_base}/xy_utils.sh"
    fi
    # 取前 64 KB 测吞吐，比拉完整文件快得多；不支持 Range 的站回 200 也能算
    out=$(curl -sL -o /dev/null -r 0-65535 -w '%{http_code}|%{speed_download}' \
        --connect-timeout 6 --max-time 15 "$url" 2>/dev/null)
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
            cs=$(_gh_probe_speed "$cached")
            if [ "${cs:-0}" -ge 100000 ]; then
                GH_BASE="${cached}/${_raw_base}"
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
        sp=$(_gh_probe_speed "")
        [ "${sp:-0}" -ge 20000 ] || exit 1
        printf '%s D\n' "$sp" > "${tmpd}/_direct_src"
    ) &
    local pids=($!)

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
    all_list=$(printf '%s\n' "$ranked" | tail -n +2 | awk '{print $2}' | tr '\n' ' ')

    if [ "$best_src" = "D" ]; then
        GH_BASE="$_raw_base"
        GH_PROXY_VALUE="https://"
        GITHUB_OK=1
        echo -e "  ${Green}✔${Font} 直连最快（$((best_speed / 1024)) KB/s），直接下载"
        [ -n "$all_list" ] && echo -e "     备选加速站：${all_list% }"
        echo ""
        return 0
    fi

    echo -e "  ${Green}✔${Font} 采用加速站：${best_src}（$((best_speed / 1024)) KB/s）"
    [ -n "$all_list" ] && echo -e "     备选：$([ -n "$all_list" ] && echo "$all_list" | sed 's/ D / 直连 /')"
    GH_BASE="${best_src}/${_raw_base}"
    GH_PROXY_VALUE="${best_src}/"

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
# 加速站在 chunked / 多段 302 情况下不给 Content-Length，再用 Range 探一次
_fetch_total() {
    local url="$1" h v try=1
    while [ $try -le 2 ]; do
        # 先走真实 GET 路径（Range 0-0），加速站对 HEAD 常额外限流，GET 命中率更高
        h=$(curl -s -o /dev/null -D - --connect-timeout 8 --max-time 18 \
            -H 'Range: bytes=0-0' "$url" 2>/dev/null | tr -d '\r')
        v=$(printf '%s\n' "$h" | awk '
            tolower($1)=="content-range:"{ n=split($0,b,"/"); if (b[n]+0 > m) m=b[n]+0 }
            tolower($1)=="content-length:"{ if ($2+0 > m) m=$2+0 }
            END{ if (m > 0) print m }')
        if [ -n "$v" ]; then printf '%s' "$v"; return 0; fi
        try=$((try + 1))
    done
    # 兜底：常规 HEAD（跟随跳转）
    h=$(curl -sIL --connect-timeout 8 --max-time 15 "$url" 2>/dev/null | tr -d '\r')
    v=$(printf '%s\n' "$h" | awk '
        tolower($1)=="content-length:"{ if ($2+0 > m) m=$2+0 }
        tolower($1)=="content-range:"{ n=split($0,b,"/"); if (b[n]+0 > m) m=b[n]+0 }
        END{ if (m > 0) print m }')
    printf '%s' "${v:-0}"
}

download_with_progress() {
    local url="$1" out="$2" label="$3"
    local total=0

    total=$(_fetch_total "$url")

    : > "$out" 2>/dev/null
    local errf="${GBOX_TMP}/.gbx_err_$$"
    : > "$errf" 2>/dev/null
    # --retry：加速站偶发断流，先让 curl 自己重试两次再放弃
    # 低速限速阈值放宽到 2KB/s 持续 30s，避免中国移动网络起步阶段被误杀
    curl -sL --connect-timeout 15 --max-time 180 \
        --retry 2 --retry-delay 1 --retry-connrefused \
        --speed-time 30 --speed-limit 2048 \
        "$url" -o "$out" 2>"$errf" &
    local pid=$!

    local cur
    while kill -0 "$pid" 2>/dev/null; do
        cur=$(stat -c%s "$out" 2>/dev/null || echo 0)
        if [ "$total" -gt 0 ] 2>/dev/null; then
            printf "\r\033[2K  %-13s [ %9s / %9s  %3d%% ]" \
                "$label" "$(_fmt_size "$cur")" "$(_fmt_size "$total")" $((cur * 100 / total))
        else
            printf "\r\033[2K  %-13s [ %9s /   --   ]" "$label" "$(_fmt_size "$cur")"
        fi
        sleep 0.2
    done
    wait "$pid"
    local rc=$?
    cur=$(stat -c%s "$out" 2>/dev/null || echo 0)

    rm -f "$errf"
    if [ "$rc" -eq 0 ] && [ "$cur" -gt 0 ]; then
        if [ "$total" -gt 0 ] 2>/dev/null; then
            printf "\r\033[2K  %-13s [ %9s / %9s  100%% ]\n" \
                "$label" "$(_fmt_size "$cur")" "$(_fmt_size "$cur")"
        else
            printf "\r\033[2K  %-13s [ %9s ]\n" "$label" "$(_fmt_size "$cur")"
        fi
        return 0
    fi
    printf "\r\033[2K  %-13s [     下载失败     ]\n" "$label"
    if [ -s "$errf" ]; then
        echo -e "  ${Yellow}原因：$(tr '\n' ' ' < "$errf" | cut -c1-140)${Font}"
    fi
    rm -f "$errf"
    return 1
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
    GH_BASE="${XY_INSTALL_BASE}"
    GH_PROXY_VALUE="https://"
    DOCKER_HUB_OK=1
    GITHUB_OK=1
else
    net_check
    if [ "${GBOX_NO_ACCEL:-}" = "1" ]; then
        WARN "已设置 GBOX_NO_ACCEL=1，跳过全部加速配置，强制直连"
        GH_BASE="$_raw_base"
        GH_PROXY_VALUE="https://"
        echo ""
    else
        if [ $DOCKER_HUB_OK -eq 0 ]; then
            setup_docker_mirrors
        else
            echo -e "${INFO} Docker Hub 直连可用，跳过镜像加速配置"
            echo ""
        fi
        setup_gh_base
    fi
fi

# 下载全部脚本，失败自动换源
BASE_URLS=()
[ -n "$GH_BASE" ] && BASE_URLS+=("$GH_BASE")
for a in "${GH_ACCELS[@]}"; do
    [ "${a}/${_raw_base}" = "$GH_BASE" ] || BASE_URLS+=("${a}/${_raw_base}")
done
[ "$_raw_base" = "$GH_BASE" ] || BASE_URLS+=("$_raw_base")

echo -e "${INFO} 第四步：下载脚本"
echo ""

PREFERRED_BASE=""
fetch_one() {
    local file="$1" url base ok=1
    local urls=()
    [ -n "$PREFERRED_BASE" ] && urls+=("$PREFERRED_BASE")
    for base in "${BASE_URLS[@]}"; do
        [ "$base" = "$PREFERRED_BASE" ] || urls+=("$base")
    done

    for base in "${urls[@]}"; do
        url="${base}/${file}"
        if download_with_progress "$url" "${GBOX_TMP}/${file}" "$file"; then
            # 移除 UTF-8 BOM
            sed -i '1s/^\xEF\xBB\xBF//' "${GBOX_TMP}/${file}" 2>/dev/null
            case "$file" in
                "xy_ailg.sh")  grep -q "fuck_docker"    "${GBOX_TMP}/${file}" && ok=0 ;;
                "xy_utils.sh") grep -q "setup_colors"   "${GBOX_TMP}/${file}" && ok=0 ;;
                "xy_sync.sh")  grep -q "xy_emby_sync"   "${GBOX_TMP}/${file}" && ok=0 ;;
                "share_resources.sh") grep -q "select_share_resources" "${GBOX_TMP}/${file}" && ok=0 ;;
                "gbox_panel.py") grep -q "X-ACCESS-TOKEN" "${GBOX_TMP}/${file}" && ok=0 ;;
            esac
            if [ $ok -eq 0 ]; then
                PREFERRED_BASE="$base"
                return 0
            fi
            WARN "${file} 内容校验未通过，换源重试"
            rm -f "${GBOX_TMP}/${file}"
        else
            WARN "${base} 拉取失败，换源重试"
        fi
    done
    return 1
}

download_success=0
utils_success=0
sync_success=0
for file in "${SCRIPT_FILES[@]}"; do
    if fetch_one "$file"; then
        case "$file" in
            "xy_ailg.sh")  download_success=1 ;;
            "xy_utils.sh") utils_success=1 ;;
            "xy_sync.sh")  sync_success=1 ;;
        esac
    fi
done
echo ""

if [ $download_success -eq 1 ] && [ $utils_success -eq 1 ] && [ $sync_success -eq 1 ]; then
    chmod +x "${GBOX_TMP}"/xy_ailg.sh "${GBOX_TMP}"/xy_utils.sh "${GBOX_TMP}"/xy_sync.sh "${GBOX_TMP}"/gbox_panel.py 2>/dev/null

    # 主脚本完整性自检：确认下载到的 xy_ailg.sh 带 v0.1.1+ 的短路逻辑
    # raw.githubusercontent 有 CDN 缓存，偶尔会下发旧版，这里提前告知而不是静默重复探测
    if grep -q 'GBOX_NET_READY' "${GBOX_TMP}/xy_ailg.sh" 2>/dev/null; then
        :
    else
        WARN "下载到的主脚本为旧版（缺少网络检测短路），本次会再探测一遍网络"
    fi

    # 把网络结论交给主脚本，避免它开机再探测一遍
    export GBOX_NET_READY=1
    export GBOX_GH_DIRECT=$GITHUB_OK
    export skip_choose_mirror="Y"
    [ -n "$GH_PROXY_VALUE" ] && export gh_proxy="$GH_PROXY_VALUE"

    echo -e "${INFO} 第五步：启动主程序"
    echo ""
    # 行内变量前缀再传一遍：即使上层 export 因 sudo/子 shell 丢失也能生效
    _ghp_env=""
    [ -n "$GH_PROXY_VALUE" ] && _ghp_env="gh_proxy=$GH_PROXY_VALUE"
    GBOX_NET_READY=1 \
    GBOX_GH_DIRECT=$GITHUB_OK \
    skip_choose_mirror="Y" \
    $_ghp_env \
    bash "${GBOX_TMP}/xy_ailg.sh" "$@"
else
    ERROR "脚本下载失败，请检查网络连接后重试！"
    [ $download_success -eq 0 ] && ERROR "主脚本 xy_ailg.sh 下载失败"
    [ $utils_success -eq 0 ]    && ERROR "工具脚本 xy_utils.sh 下载失败"
    [ $sync_success -eq 0 ]     && ERROR "同步脚本 xy_sync.sh 下载失败"
    exit 1
fi