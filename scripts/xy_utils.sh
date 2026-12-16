#!/bin/bash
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
# 小雅G-Box工具函数库
# ——————————————————————————————————————————————————————————————————————————————————    
# 包含以下功能模块:
# - 颜色输出函数
# - 系统检查和依赖安装
# - 通用工具函数
# - Docker相关操作
# - Emby 6908端口屏蔽功能（从DDS大佬脚本移植而来）
#
# Copyright (c) 2025 AI老G <https://space.bilibili.com/252166818>
# ——————————————————————————————————————————————————————————————————————————————————

# ——————————————————————————————————————————————————————————————————————————————————
# 颜色输出函数
# ——————————————————————————————————————————————————————————————————————————————————
# ===== fork patch 001: 可配置基址（改自建源只需改这一行/或设同名环境变量）=====
AILG_BASE="${AILG_BASE:-https://ailg.ggbond.org}"
# =====================================================================
setup_colors() {
    Blue="\033[1;34m"
    Green="\033[1;32m"
    Red="\033[1;31m"
    Yellow="\033[1;33m"
    Cyan="\033[1;36m"
    NC="\033[0m"
    INFO="[${Green}INFO${NC}]"
    ERROR="[${Red}ERROR${NC}]"
    WARN="[${Yellow}WARN${NC}]"
}

function INFO() {
    echo -e "${INFO} ${1}"
}
function ERROR() {
    echo -e "${ERROR} ${1}"
}
function WARN() {
    echo -e "${WARN} ${1}"
}


command_exists() {
    command -v "$1" >/dev/null 2>&1
}

check_root() {
    if [[ $EUID -ne 0 ]]; then
        ERROR "此脚本必须以 root 身份运行！"
        INFO "请在ssh终端输入命令 'sudo -i' 回车，再输入一次当前用户密码，切换到 root 用户后重新运行脚本。"
        exit 1
    fi
}

check_env() {
    local required_commands=(
        "curl" "wget"
        "jq"
        "docker"
        "grep" "sed" "awk"
        "stat"
        "du" "df" "mount" "umount" "losetup"
        "ps" "kill"
    )

    for cmd in "${required_commands[@]}"; do
        if ! command -v "$cmd" &> /dev/null; then
            WARN "缺少命令: $cmd，尝试安装..."
            if ! install_command "$cmd"; then
                ERROR "安装 $cmd 失败，请手动安装后再运行脚本"
                return 1
            fi
        fi
    done

    if ! docker info &> /dev/null; then
        ERROR "Docker 未运行或者当前用户无权访问 Docker"
        return 1
    fi

    if ! grep -q 'alias gbox' /etc/profile; then
        echo -e "alias gbox='bash -c \"\$(curl -sSLf ${AILG_BASE}/xy_install.sh)\"'" >> /etc/profile
    fi
    source /etc/profile

    emby_list=()
    emby_order=()
    img_order=()
    
    return 0
}

install_command() {
    local pkg="$1"

    case "$pkg" in
        "docker") 
            _install_docker
            return $?
            ;;
        "losetup"|"mount"|"umount") pkg="util-linux" ;;
        "kill"|"ps"|"pkill") pkg="procps" ;;
        "grep"|"cp"|"mv"|"awk"|"sed"|"stat"|"du"|"df") pkg="coreutils" ;;
    esac

    if command -v apt-get &> /dev/null; then
        apt-get update -y
        apt-get install -y "$pkg"
    elif command -v yum &> /dev/null; then
        yum makecache fast
        yum install -y "$pkg"
    elif command -v dnf &> /dev/null; then
        dnf makecache
        dnf install -y "$pkg"
    elif command -v zypper &> /dev/null; then
        zypper refresh
        zypper install -y "$pkg"
    elif command -v pacman &> /dev/null; then
        pacman -Sy
        pacman -S --noconfirm "$pkg"
    elif command -v brew &> /dev/null; then
        brew update
        brew install "$pkg"
    elif command -v apk &> /dev/null; then
        apk update
        apk add --no-cache "$pkg"
    elif command -v opkg &> /dev/null; then
        opkg update
        case "$pkg" in
            "awk") pkg="gawk" ;; 
            "stat") pkg="coreutils-stat" ;;
            "du"|"df") pkg="coreutils" ;;
            "mount"|"umount") pkg="mount-utils" ;;
            *) pkg="$pkg" ;;
        esac
        opkg install "$pkg"
    else
        ERROR "未找到支持的包管理器，请手动安装 $pkg"
        return 1
    fi

    if ! command -v "$pkg" &> /dev/null; then
        ERROR "$pkg 安装失败"
        return 1
    fi

    return 0
}

function _install_docker() {
    if ! command -v docker &> /dev/null; then
        WARN "docker 未安装，脚本尝试自动安装..."
        wget -qO- get.docker.com | bash
        if ! command -v docker &> /dev/null; then
            ERROR "docker 安装失败，请手动安装！"
            exit 1
        fi
    fi

    if ! docker info &> /dev/null; then
        ERROR "Docker 未运行或者当前用户无权访问 Docker"
        return 1
    fi
}

check_qnap() {
    if grep -Eqi "QNAP" /etc/issue > /dev/null 2>&1; then
        INFO "检测到您是QNAP威联通系统，正在尝试更新安装环境，以便速装emby……"
        
        if ! command -v opkg &> /dev/null; then
            wget -O - http://bin.entware.net/x64-k3.2/installer/generic.sh | sh
            echo 'export PATH=$PATH:/opt/bin:/opt/sbin' >> ~/.profile
            source ~/.profile
        fi

        [ -f /bin/mount ] && mv /bin/mount /bin/mount.bak
        [ -f /bin/umount ] && mv /bin/umount /bin/umount.bak
        [ -f /usr/local/sbin/losetup ] && mv /usr/local/sbin/losetup /usr/local/sbin/losetup.bak

        opkg update

        for pkg in mount-utils losetup; do
            success=false
            for i in {1..3}; do
                if opkg install $pkg; then
                    success=true
                    break
                else
                    INFO "尝试安装 $pkg 失败，重试中 ($i/3)..."
                fi
            done
            if [ "$success" = false ]; then
                INFO "$pkg 安装失败，恢复备份文件并退出脚本。"
                [ -f /bin/mount.bak ] && mv /bin/mount.bak /bin/mount
                [ -f /bin/umount.bak ] && mv /bin/umount.bak /bin/umount
                [ -f /usr/local/sbin/losetup.bak ] && mv /usr/local/sbin/losetup.bak /usr/local/sbin/losetup
                exit 1
            fi
        done

        if [ -f /opt/bin/mount ] && [ -f /opt/bin/umount ] && [ -f /opt/sbin/losetup ]; then
            cp /opt/bin/mount /bin/mount
            cp /opt/bin/umount /bin/umount
            cp /opt/sbin/losetup /usr/local/sbin/losetup
            INFO "已完成安装环境更新！"
        else
            INFO "安装文件缺失，恢复备份文件并退出脚本。"
            [ -f /bin/mount.bak ] && mv /bin/mount.bak /bin/mount
            [ -f /bin/umount.bak ] && mv /bin/umount.bak /bin/umount
            [ -f /usr/local/sbin/losetup.bak ] && mv /usr/local/sbin/losetup.bak /usr/local/sbin/losetup
            exit 1
        fi
    fi
}


check_path() {
    dir_path=$1
    if [[ ! -d "$dir_path" ]]; then
        read -t 60 -erp "您输入的目录不存在，按Y/y创建，或按其他键退出！" yn || {
            echo ""
            INFO "等待输入超时，默认不创建目录并退出"
            exit 0
        }
        case $yn in
        [Yy]*)
            mkdir -p $dir_path
            if [[ ! -d $dir_path ]]; then
                echo "您的输入有误，目录创建失败，程序退出！"
                exit 1
            else
                chmod 777 $dir_path
                INFO "${dir_path}目录创建成功！"
            fi
            ;;
        *) exit 0 ;;
        esac
    fi
}

# ——— 安装路径：给推荐值，同时允许用户自由修改 ———
# 推荐值与 AI老G 原版保持完全一致（G-Box 安装用 /etc/g-box，配置检测用 /etc/xiaoya）
# 这样做是因为该路径会同时决定 G-Box 容器挂载点、Emby 挂载、xy-emd 与 img 的关联方式，
# 自成一套会与原版行为产生偏差

# ask_install_path <推荐路径> <用途说明> [目标变量名，默认 config_dir]
# 回车采纳推荐值，也可输入任意绝对路径；随后沿用原版 check_path 做存在性校验与创建
# 探测遗留的 xiaoya/g-box 配置目录（容器已被删除、但数据还在宿主机上的场景）
# 只做有限路径的 glob，不递归全盘扫描；用「有效判据」过滤掉空壳目录
detect_legacy_config_dir() {
    local c found=()
    for c in \
        /etc/xiaoya /etc/g-box \
        /vol*/[0-9]*/xiaoya/g-box /vol*/[0-9]*/xiaoya \
        /volume*/xiaoya/g-box /volume*/xiaoya \
        /mnt/*/xiaoya/g-box /mnt/*/xiaoya \
        /data/xiaoya/g-box /opt/xiaoya/g-box; do
        [ -d "$c" ] || continue
        # 有效配置目录至少要有一个能证明"这里装过"的文件
        if [ -f "$c/atv.mv.db" ] || [ -f "$c/docker_address.txt" ] || \
           [ -f "$c/myopentoken.txt" ] || [ -f "$c/mytoken.txt" ]; then
            found+=("$c")
        fi
    done
    [ ${#found[@]} -eq 0 ] && return 1
    printf '%s\n' "${found[@]}"
}

ask_install_path() {
    local def="$1" what="${2:-配置目录}" var="${3:-config_dir}" input

    echo -e "\033[1;33m请设置 ${what}\033[0m"
    echo -e "  推荐路径：\033[1;32m${def}\033[0m（与 AI老G 原版一致）"
    while :; do
        read -erp "直接回车使用推荐路径，或输入其他完整路径：" input
        input="${input:-$def}"
        input="${input%/}"
        input="${input:-/}"
        case "$input" in
            /*) break ;;
            *) WARN "请使用以 / 开头的绝对路径" ;;
        esac
    done

    printf -v "$var" '%s' "$input"
    check_path "$input"
    INFO "${what}：${Blue}${input}${NC}"
}

setup_status() {
    if docker container inspect "${1}" > /dev/null 2>&1; then
        echo -e "${Green}已安装${NC}"
    else
        echo -e "${Red}未安装${NC}"
    fi
}

check_port() {
    local check_command result
    local port_conflict=0
    local port_conflict_list=()
    local ports_to_check=()

    case "$1" in
        "emby")
            ports_to_check=(6908)
            ;;
        "g-box")
            ports_to_check=(2345 2346 4567 5678)
            ;;
        *)
            ports_to_check=("$1")
            ;;
    esac

    if [[ "${OSNAME}" = "macos" ]]; then
        check_command=lsof
    else
        if ! command -v netstat > /dev/null 2>&1; then
            if ! command -v lsof > /dev/null 2>&1; then
                WARN "未检测到 netstat 或 lsof 命令，跳过端口检查！"
                return 0
            else
                check_command=lsof
            fi
        else
            check_command=netstat
        fi
    fi

    for port in "${ports_to_check[@]}"; do
        if [ "${check_command}" == "netstat" ]; then
            if result=$(netstat -tuln | awk -v port="${port}" '$4 ~ ":"port"$"'); then
                if [ -z "${result}" ]; then
                    INFO "${port} 端口通过检测！"
                else
                    ERROR "${port} 端口被占用！"
                    echo "$(netstat -tulnp | awk -v port="${port}" '$4 ~ ":"port"$"')"
                    port_conflict=$((port_conflict + 1))
                    port_conflict_list+=($port)
                fi
            else
                WARN "检测命令执行错误，跳过 ${port} 端口检查！"
            fi
        elif [ "${check_command}" == "lsof" ]; then
            if ! lsof -i :"${port}" > /dev/null; then
                INFO "${port} 端口通过检测！"
            else
                ERROR "${port} 端口被占用！"
                echo "$(lsof -i :"${port}")"
                port_conflict=$((port_conflict + 1))
                port_conflict_list+=($port)
            fi
        fi
    done

    if [ $port_conflict -gt 0 ]; then
        ERROR "存在 ${port_conflict} 个端口冲突，冲突端口如下："
        for port in "${port_conflict_list[@]}"; do
            echo -e "${Red}端口 ${port} 被占用，请解决后重试！${NC}"
        done
    fi

    export PORT_CONFLICT_COUNT=$port_conflict
    export PORT_CONFLICT_LIST=("${port_conflict_list[@]}")

    return $port_conflict
}

check_space() {
    free_size=$(df -P "$1" | tail -n1 | awk '{print $4}')
    free_size_G=$((free_size / 1024 / 1024))
    if [ "$free_size_G" -lt "$2" ]; then
        ERROR "空间剩余容量不够：${free_size_G}G 小于最低要求${2}G"
        return 1
    else
        INFO "磁盘可用空间：${free_size_G}G"
        return 0
    fi
}

check_loop_support() {
    if [ ! -e /dev/loop-control ]; then
        if ! lsmod | awk '$1 == "loop"'; then
            if ! command -v modprobe &> /dev/null; then
                echo "modprobe command not found."
                return 1
            else
                if modprobe loop; then
                    if ! mknod -m 660 /dev/loop-control c 10 237; then
                        ERROR "您的系统环境不支持直接挂载loop回循设备，无法安装速装版emby，请手动启用该功能后重新运行脚本安装！或用DDS大佬脚本安装原版小雅emby！" && exit 1
                    fi
                else
                    ERROR "您的系统环境不支持直接挂载loop回循设备，无法安装速装版emby，请手动启用该功能后重新运行脚本安装！或用DDS大佬脚本安装原版小雅emby！" && exit 1
                fi
            fi
        fi
    fi

    test_loop_device=""
    
    if test_loop_device=$(losetup -f 2>/dev/null) && [ -n "$test_loop_device" ]; then
        if [ ! -e "$test_loop_device" ]; then
            loop_num=$(echo "$test_loop_device" | grep -o '[0-9]\+$')
            if ! mknod "$test_loop_device" b 7 "$loop_num" 2>/dev/null; then
                test_loop_device=""
            fi
        fi
    fi
    
    if [ -n "$test_loop_device" ]; then
        local loop_cache="${config_dir:-/etc/xiaoya}/loop_test.img"
        if [ -s "$loop_cache" ] && [ "$(stat -c%s "$loop_cache" 2>/dev/null || echo 0)" -gt 1024000 ]; then
            cp -f "$loop_cache" ${GBOX_TMP}/loop_test.img && INFO "复用本地缓存的 loop 测试文件，跳过下载"
        else
            for i in {1..3}; do
                INFO "下载 loop 环境测试文件（第${i}/3 次，约1MB，断点续传）……"
                curl -sSLf -C - --max-time 60 -o ${GBOX_TMP}/loop_test.img "${AILG_BASE}/loop_test.img" 2>/dev/null || WARN "第${i}次未下完，继续续传"
                if [ -f ${GBOX_TMP}/loop_test.img ] && [ "$(stat -c%s ${GBOX_TMP}/loop_test.img 2>/dev/null || echo 0)" -gt 1024000 ]; then
                    break
                fi
            done
            if [ -f ${GBOX_TMP}/loop_test.img ] && [ "$(stat -c%s ${GBOX_TMP}/loop_test.img 2>/dev/null || echo 0)" -gt 1024000 ]; then
                cp -f ${GBOX_TMP}/loop_test.img "$loop_cache" 2>/dev/null && INFO "loop 测试文件已缓存到 ${loop_cache}"
            fi
        fi
        if [ ! -f ${GBOX_TMP}/loop_test.img ] || [ "$(stat -c%s ${GBOX_TMP}/loop_test.img 2>/dev/null || echo 0)" -le 1024000 ]; then
            ERROR "loop 测试文件下载失败（源站慢或不可达）"
            read -erp "是否跳过 loop 环境检测继续安装？（Y/n，默认Y）" skip_loop
            if [[ "${skip_loop}" == [Nn] ]]; then
                exit 1
            fi
            INFO "已跳过 loop 环境检测，继续后续流程（如后续镜像挂载失败，请检查系统 loop 支持）"
            rm -f ${GBOX_TMP}/loop_test.img
            return 0
        fi
        if ! losetup -o 35 "$test_loop_device" ${GBOX_TMP}/loop_test.img > /dev/null 2>&1; then
            ERROR "您的系统环境不支持直接挂载loop回循设备，无法安装速装版emby，建议排查losetup命令后重新运行脚本安装！或用DDS大佬脚本安装原版小雅emby！"
            rm -rf "${GBOX_TMP:?}/loop_test.img"
            exit 1
        else
            mkdir -p ${GBOX_TMP}/loop_test
            if ! mount "$test_loop_device" ${GBOX_TMP}/loop_test; then
                ERROR "您的系统环境不支持直接挂载loop回循设备，无法安装速装版emby，建议排查mount命令后重新运行脚本安装！或用DDS大佬脚本安装原版小雅emby！"
                rm -rf "${GBOX_TMP:?}/loop_test" "${GBOX_TMP:?}/loop_test.img"
                exit 1
            else
                umount ${GBOX_TMP}/loop_test
                losetup -d "$test_loop_device"
                rm -rf "${GBOX_TMP:?}/loop_test" "${GBOX_TMP:?}/loop_test.img"
                return 0
            fi
        fi
    else
        ERROR "无法找到可用的loop设备进行测试，请检查系统loop设备支持！" && exit 1
    fi
}


function docker_pull() {
    [ -z "${config_dir}" ] && get_config_path

    # ============ 通道 ① 的界限：Docker 镜像只走「镜像站前缀」 ============
    # 不论是本脚本现场测速，还是 install.sh 已经选好源（skip_choose_mirror=Y），
    # 都从 <配置目录>/docker_mirrors.txt 取源，拼 <镜像站>/<repo:tag> 去拉。
    #
    # 绝不能再退化成裸 docker pull：那等于把加速权交给 daemon 的 registry-mirrors，
    # 而那份列表是 fix_docker() 用 GBOX_DOCKER_MIRRORS 全量写进去的，与 docker_mirrors.txt
    # 不同源、也没测活，里面还躺着早已失效的站。更致命的是裸拉没有超时 ——
    # dockerd 的 Go HTTP client 不设读超时，撞上只建连不回包的站就会永久挂住
    # （线上实测：7 分 37 秒、read_bytes 全程为 0，最后只能 Ctrl+C）。
    mirrors=()
    if [ -f "${config_dir}/docker_mirrors.txt" ]; then
        while IFS= read -r line; do
            [ -n "$line" ] && mirrors+=("$line")
        done < "${config_dir}/docker_mirrors.txt"
    fi

    if [ ${#mirrors[@]} -eq 0 ]; then
        if [[ "$skip_choose_mirror" == [Yy] ]]; then
            # install.sh 声称源已选好、文件却不在：直连兜底，但必须封顶
            WARN "未找到 ${config_dir}/docker_mirrors.txt，改用直连拉取（单源最多等 300 秒）"
            mirrors=("docker.io")
        else
            ERROR "${config_dir}/docker_mirrors.txt 文件不存在！"
            return 1
        fi
    elif [[ "$skip_choose_mirror" == [Yy] ]]; then
        INFO "使用已选定的镜像代理：${mirrors[*]}"
    else
        INFO "正在从${config_dir}/docker_mirrors.txt文件获取代理点配置……"
    fi

    if command -v mktemp > /dev/null 2>&1; then
        tempfile=$(mktemp)
    else
        tempfile="${GBOX_TMP}/docker_pull_$$.tmp"
        touch "$tempfile"
    fi

    for mirror in "${mirrors[@]}"; do
        if [[ "${mirror}" == "docker.io" ]]; then
            INFO "正在直连拉取镜像：${1}（单次最多等 300 秒）"
        else
            INFO "正在从${mirror}代理点为您下载镜像：${1}"
        fi

        # 每轮先清空，避免上一轮的 Digest 残留把失败误判成成功
        : > "$tempfile"

        if command -v timeout > /dev/null 2>&1; then
            # 2>&1 是为了把 dockerd 的报错也落进 tempfile，卡住时能看出卡在哪一层
            timeout 300 docker pull "${mirror}/${1}" 2>&1 | tee "$tempfile"
        else
            (docker pull "${mirror}/${1}" 2>&1 | tee "$tempfile") &
            pull_pid=$!

            wait_time=0
            while kill -0 $pull_pid 2>/dev/null && [ $wait_time -lt 200 ]; do
                sleep 5
                wait_time=$((wait_time + 5))
            done

            if [ $wait_time -ge 200 ]; then
                kill $pull_pid 2>/dev/null
                wait $pull_pid 2>/dev/null
                WARN "下载超时，正在尝试下一个镜像源..."
                continue
            fi
        fi

        local_sha=$(grep 'Digest: sha256' "$tempfile" | awk -F':' '{print $3}')

        if [ -n "${local_sha}" ]; then
            INFO "${1} 镜像拉取成功！"
            if [ -f "${config_dir}/ailg_sha.txt" ]; then
                sed -i "\#${1}#d" "${config_dir}/ailg_sha.txt"
            fi
            echo "${1} ${local_sha}" >> "${config_dir}/ailg_sha.txt"

            [[ "${mirror}" == "docker.io" ]] && rm -f "$tempfile" && return 0

            if [ "${mirror}/${1}" != "${1}" ]; then
                docker tag "${mirror}/${1}" "${1}" && docker rmi "${mirror}/${1}"
            fi

            rm -f "$tempfile"
            return 0
        else
            WARN "${1} 从 ${mirror} 拉取失败，正在尝试下一个镜像源..."
        fi
    done

    rm -f "$tempfile"
    ERROR "已尝试所有镜像源，均无法拉取 ${1}，请检查网络后再试！"
    WARN "如需重新测速选择代理，请删除 ${config_dir}/docker_mirrors.txt 文件后重新运行脚本！"
    return 1
}

update_ailg() {
    [ -n "$1" ] && update_img="$1" || { ERROR "未指定更新镜像的名称"; exit 1; }
    [ -z "${config_dir}" ] && get_config_path
    
    local containers_info_file=""
    local containers_count=0
    
    local processed_containers=()
    
    if command -v jq &> /dev/null; then
        containers_info_file="${GBOX_TMP}/containers_${update_img//[:\/]/_}.json"
        INFO "检查是否有容器依赖镜像 ${update_img}..."
        for container_id in $(docker ps -a --filter "ancestor=${update_img}" --format "{{.ID}}"); do
            local already_processed=0
            for processed_id in "${processed_containers[@]}"; do
                if [[ "$processed_id" == "$container_id" ]]; then
                    already_processed=1
                    break
                fi
            done
            
            if [[ $already_processed -eq 1 ]]; then
                continue
            fi
            
            processed_containers+=("$container_id")
            containers_count=$((containers_count + 1))
            
            docker inspect "$container_id" >> "$containers_info_file"
            
            container_name=$(docker inspect --format '{{.Name}}' "$container_id" | sed 's/^\///')
            INFO "找到依赖容器: $container_name (ID: $container_id)"
            
            INFO "删除容器 $container_name..."
            docker rm -f "$container_id"
        done
    else
        containers_info_file="${GBOX_TMP}/containers_${update_img//[:\/]/_}.txt"
        INFO "检查是否有容器依赖镜像 ${update_img}..."
        for container_id in $(docker ps -a --filter "ancestor=${update_img}" --format "{{.ID}}"); do
            local already_processed=0
            for processed_id in "${processed_containers[@]}"; do
                if [[ "$processed_id" == "$container_id" ]]; then
                    already_processed=1
                    break
                fi
            done
            
            if [[ $already_processed -eq 1 ]]; then
                continue
            fi
            
            processed_containers+=("$container_id")
            containers_count=$((containers_count + 1))
            
            container_name=$(docker inspect --format '{{.Name}}' "$container_id" | sed 's/^\///')
            INFO "找到依赖容器: $container_name (ID: $container_id)"
            
            container_status=$(docker inspect --format '{{.State.Status}}' "$container_id")
            echo "CONTAINER_STATUS=$container_status" >> "$containers_info_file"
            
            echo "CONTAINER_NAME=$container_name" >> "$containers_info_file"
            
            network_mode=$(docker inspect --format '{{.HostConfig.NetworkMode}}' "$container_id")
            echo "NETWORK_MODE=$network_mode" >> "$containers_info_file"
            
            restart_policy=$(docker inspect --format '{{.HostConfig.RestartPolicy.Name}}' "$container_id")
            echo "RESTART_POLICY=$restart_policy" >> "$containers_info_file"
            
            privileged=$(docker inspect --format '{{.HostConfig.Privileged}}' "$container_id")
            echo "PRIVILEGED=$privileged" >> "$containers_info_file"
            
            echo "MOUNTS_START" >> "$containers_info_file"
            docker inspect "$container_id" --format '{{range .Mounts}}{{if eq .Type "bind"}}{{.Source}}:{{.Destination}} {{end}}{{end}}' >> "$containers_info_file"
            echo "MOUNTS_END" >> "$containers_info_file"
            
            echo "ENV_START" >> "$containers_info_file"
            docker inspect --format '{{range .Config.Env}}{{.}} {{end}}' "$container_id" >> "$containers_info_file"
            echo "ENV_END" >> "$containers_info_file"
            
            echo "PORTS_START" >> "$containers_info_file"
            docker inspect --format '{{range $p, $conf := .HostConfig.PortBindings}}{{(index $conf 0).HostPort}}:{{$p}} {{end}}' "$container_id" >> "$containers_info_file"
            echo "PORTS_END" >> "$containers_info_file"
            
            echo "CONTAINER_END" >> "$containers_info_file"
            
            INFO "删除容器 $container_name..."
            docker rm -f "$container_id"
        done
    fi
    
    docker rmi "${update_img}_old" > /dev/null 2>&1
    docker tag "${update_img}" "${update_img}_old" > /dev/null 2>&1
    
    if [ -f $config_dir/ailg_sha.txt ]; then
        local_sha=$(grep -E "${update_img}" "$config_dir/ailg_sha.txt" | awk '{print $2}')
    else
        local_sha=$(docker inspect -f'{{index .RepoDigests 0}}' "${update_img}" 2>/dev/null | cut -f2 -d:)
    fi
    
    for i in {1..3}; do
        remote_sha=$(curl -sSLf --max-time 12 ${AILG_BASE}/ailg_sha_remote.txt 2>/dev/null | grep -E "${update_img}" | awk '{print $2}')
        [ -n "${remote_sha}" ] && break
    done
    echo "remote_sha: $remote_sha"
    echo "local_sha: $local_sha"

    if [ -z "${remote_sha}" ]; then
        local org_name=$(echo "${update_img}" | cut -d'/' -f1)
        local img_name=$(echo "${update_img}" | cut -d'/' -f2 | cut -d':' -f1)
        local tag=$(echo "${update_img}" | cut -d'/' -f2 | cut -d':' -f2)
        for i in {1..3}; do
            remote_sha=$(curl -s -m 12 "https://hub.docker.com/v2/repositories/${org_name}/${img_name}/tags/${tag}" 2>/dev/null | grep -oE '[0-9a-f]{64}' | tail -1)
            [ -n "${remote_sha}" ] && break
        done
    fi

    # ── 版本判定（v0.1.10 起）──────────────────────────────────────────
    # 原则：拿不到远端 tag 就明确失败，绝不因为"无法判断"去删掉本地可用镜像。
    if [ -z "${remote_sha}" ]; then
        ERROR "无法获取 ${update_img} 的远端版本号，镜像更新失败（本地镜像保持不变）"
        WARN "请检查网络或镜像仓库可达性后重试，本次继续使用本地已有版本"
        docker rmi "${update_img}_old" > /dev/null 2>&1
        if [ $containers_count -gt 0 ] && [ -f "$containers_info_file" ]; then
            if command -v jq &> /dev/null && [[ "$containers_info_file" == *".json" ]]; then
                restore_containers "$containers_info_file" "${update_img}"
            else
                restore_containers_simple "$containers_info_file" "${update_img}"
            fi
        fi
        return 1
    fi

    local local_short="${local_sha:0:12}"
    local remote_short="${remote_sha:0:12}"
    [ -z "$local_short" ] && local_short="无"

    if [ -n "${local_sha}" ] && [ "${local_sha}" = "${remote_sha}" ] && docker inspect "${update_img}" &>/dev/null; then
        INFO "${update_img} 本地已是最新版本（${remote_short}），无需更新！"
        docker rmi "${update_img}_old" > /dev/null 2>&1
        if [ $containers_count -gt 0 ] && [ -f "$containers_info_file" ]; then
            if command -v jq &> /dev/null && [[ "$containers_info_file" == *".json" ]]; then
                restore_containers "$containers_info_file" "${update_img}"
            else
                restore_containers_simple "$containers_info_file" "${update_img}"
            fi
        fi
        return 0
    fi

    INFO "发现新版本：${local_short} → ${remote_short}，开始更新 ${update_img}..."
    docker rmi "${update_img}" > /dev/null 2>&1

    retries=0
    max_retries=3
    update_success=false

    while [ $retries -lt $max_retries ]; do
        if docker_pull "${update_img}"; then
            INFO "${update_img} 镜像拉取成功！"
            update_success=true
            break
        else
            WARN "${update_img} 镜像拉取失败，正在进行第 $((retries + 1)) 次重试..."
            retries=$((retries + 1))
        fi
    done

    if [ "$update_success" = true ]; then
        INFO "镜像更新成功，准备恢复容器..."
        docker rmi "${update_img}_old" > /dev/null 2>&1

        if [ $containers_count -gt 0 ] && [ -f "$containers_info_file" ]; then
            if command -v jq &> /dev/null && [[ "$containers_info_file" == *".json" ]]; then
                restore_containers "$containers_info_file" "${update_img}"
            else
                restore_containers_simple "$containers_info_file" "${update_img}"
            fi
        fi

        return 0
    else
        ERROR "${update_img} 镜像拉取失败，已达到最大重试次数！将回滚到旧版本..."
        docker tag "${update_img}_old" "${update_img}" > /dev/null 2>&1

        if [ $containers_count -gt 0 ] && [ -f "$containers_info_file" ]; then
            if command -v jq &> /dev/null && [[ "$containers_info_file" == *".json" ]]; then
                restore_containers "$containers_info_file" "${update_img}"
            else
                restore_containers_simple "$containers_info_file" "${update_img}"
            fi
        fi

        docker rmi "${update_img}_old" > /dev/null 2>&1
        return 1
    fi
}

restore_containers() {
    local containers_file="$1"
    local image_name="$2"
    local restored_count=0
    local failed_count=0
    
    INFO "开始恢复依赖镜像 ${image_name} 的容器..."
    
    for container_id in $(jq -r '.[].Id' "$containers_file"); do
        local container_json=$(jq -r ".[] | select(.Id==\"$container_id\")" "$containers_file")
        local name=$(echo "$container_json" | jq -r '.Name' | sed 's/^\///')
        local network_mode=$(echo "$container_json" | jq -r '.HostConfig.NetworkMode')
        local restart_policy=$(echo "$container_json" | jq -r '.HostConfig.RestartPolicy.Name')
        
        # 全部用数组拼 docker run 参数，不再拼字符串交给 eval：
        # 挂载路径/环境变量里出现空格、引号、"$()" 时，拼字符串会被拆坏（静默少挂载/少变量），
        # 严重时后半句会被当成命令在宿主执行
        local -a cmd=(docker run -d --name "$name")
        
        local mount source destination type vol_name
        while read -r mount; do
            source=$(echo "$mount" | jq -r '.Source // empty')
            destination=$(echo "$mount" | jq -r '.Destination // empty')
            type=$(echo "$mount" | jq -r '.Type // empty')
            vol_name=$(echo "$mount" | jq -r '.Name // empty')
            
            # tmpfs 挂载（如 --tmpfs /run）没有 Source，`.Source // empty` 会给空串，
            # 原来会被后面 `[ -n "$source" ]` 直接跳过，重建后这个挂载就凭空消失了。
            # 更早的写法是 jq -r 不带 //empty，拿到字符串 "null" 非空 → 重建成 -v null:/run 直接失败
            if [ "$type" = "tmpfs" ]; then
                [ -n "$destination" ] && cmd+=(--tmpfs "$destination")
            elif [ "$type" != "volume" ] || [ -n "$vol_name" ]; then
                if [[ "$source" != *"@docker/volumes"* ]]; then
                    [ -n "$source" ] && [ -n "$destination" ] && cmd+=(-v "$source:$destination")
                fi
            fi
        done < <(echo "$container_json" | jq -c '.Mounts[]?')
        
        local env
        while IFS= read -r env; do
            [ -n "$env" ] && cmd+=(-e "$env")
        done < <(echo "$container_json" | jq -r '.Config.Env[]? | select(. != null)')
        
        local port_bindings container_port host_port port_mapping
        port_bindings=$(echo "$container_json" | jq -r '.HostConfig.PortBindings')
        if [ "$port_bindings" != "null" ] && [ "$port_bindings" != "{}" ]; then
            while read -r port_mapping; do
                container_port=$(echo "$port_mapping" | cut -d: -f1)
                host_port=$(echo "$port_mapping" | cut -d: -f2)
                [ -n "$container_port" ] && [ -n "$host_port" ] && cmd+=(-p "$host_port:$container_port")
            done < <(echo "$port_bindings" | jq -r 'to_entries[] | "\(.key):\(.value[0].HostPort)"')
        fi
        
        local privileged
        privileged=$(echo "$container_json" | jq -r '.HostConfig.Privileged')
        [ "$privileged" = "true" ] && cmd+=(--privileged)
        
        if [ "$network_mode" = "host" ]; then
            cmd+=(--net=host)
        elif [ -n "$network_mode" ] && [ "$network_mode" != "default" ]; then
            cmd+=(--net="$network_mode")
        fi
        
        if [ -n "$restart_policy" ] && [ "$restart_policy" != "no" ]; then
            cmd+=(--restart="$restart_policy")
        fi
        
        cmd+=("$image_name")
        
        
        container_status=$(echo "$container_json" | jq -r '.State.Status')
        INFO "恢复容器 $name..."
        if "${cmd[@]}"; then
            if [ "$container_status" = "running" ]; then
                INFO "容器 $name 恢复并启动成功"
            else
                INFO "容器 $name 恢复成功，正在恢复到原始状态（停止）..."
                docker stop "$name" > /dev/null 2>&1
                INFO "容器 $name 已停止，与原始状态一致"
            fi
            restored_count=$((restored_count + 1))
        else
            ERROR "容器 $name 恢复失败"
            failed_count=$((failed_count + 1))
        fi
    done
    
    rm -f "$containers_file"
    
    INFO "容器恢复完成: 成功 $restored_count, 失败 $failed_count"
    
    if [ $failed_count -gt 0 ]; then
        return 1
    else
        return 0
    fi
}

restore_containers_simple() {
    function restore_single_container() {
        # 用数组而不是拼字符串 + eval：路径/环境变量里的空格、引号、$() 会被 eval 拆坏甚至执行
        local -a cmd=(docker run -d --name "$container_name")
        
        if [ "$network_mode" = "host" ]; then
            cmd+=(--net=host)
        elif [ -n "$network_mode" ] && [ "$network_mode" != "default" ]; then
            cmd+=(--net="$network_mode")
        fi
        
        if [ -n "$restart_policy" ] && [ "$restart_policy" != "no" ]; then
            cmd+=(--restart="$restart_policy")
        fi
        
        if [ "$privileged" = "true" ]; then
            cmd+=(--privileged)
        fi
        
        local m e p
        for m in "${mounts[@]}"; do
            [[ "$m" == *":"* ]] && cmd+=(-v "$m")
        done
        
        for e in "${env_vars[@]}"; do
            [ -n "$e" ] && cmd+=(-e "$e")
        done
        
        for p in "${ports[@]}"; do
            [[ "$p" == *":"* ]] && cmd+=(-p "$p")
        done
        
        cmd+=("$image_name")
        
        INFO "恢复容器 $container_name..."
        if "${cmd[@]}"; then
            if [ "$container_status" = "running" ]; then
                INFO "容器 $container_name 恢复并启动成功"
            else
                INFO "容器 $container_name 恢复成功，正在恢复到原始状态（停止）..."
                docker stop "$container_name" > /dev/null 2>&1
                INFO "容器 $container_name 已停止，与原始状态一致"
            fi
            restored_count=$((restored_count + 1))
        else
            ERROR "容器 $container_name 恢复失败"
            failed_count=$((failed_count + 1))
        fi
    }
    local containers_file="$1"
    local image_name="$2"
    local restored_count=0
    local failed_count=0
    
    INFO "开始恢复依赖镜像 ${image_name} 的容器..."
    
    local container_name=""
    local network_mode=""
    local restart_policy=""
    local privileged=""
    # 用数组存：原来是 mounts="$line" 覆盖赋值，一个容器有多个挂载/环境变量时只留下最后一个
    local -a mounts=()
    local -a env_vars=()
    local -a ports=()
    local in_mounts=0
    local in_env=0
    local in_ports=0
    local container_status=""
    
    while IFS= read -r line; do
        if [[ "$line" == CONTAINER_NAME=* ]]; then
            if [ -n "$container_name" ]; then
                restore_single_container
                container_name=""
                network_mode=""
                restart_policy=""
                privileged=""
                mounts=()
                env_vars=()
                ports=()
            fi
            container_name="${line#CONTAINER_NAME=}"
        elif [[ "$line" == NETWORK_MODE=* ]]; then
            network_mode="${line#NETWORK_MODE=}"
        elif [[ "$line" == RESTART_POLICY=* ]]; then
            restart_policy="${line#RESTART_POLICY=}"
        elif [[ "$line" == PRIVILEGED=* ]]; then
            privileged="${line#PRIVILEGED=}"
        elif [[ "$line" == "MOUNTS_START" ]]; then
            in_mounts=1
        elif [[ "$line" == "MOUNTS_END" ]]; then
            in_mounts=0
        elif [[ "$line" == "ENV_START" ]]; then
            in_env=1
        elif [[ "$line" == "ENV_END" ]]; then
            in_env=0
        elif [[ "$line" == "PORTS_START" ]]; then
            in_ports=1
        elif [[ "$line" == "PORTS_END" ]]; then
            in_ports=0
        elif [[ "$line" == CONTAINER_STATUS=* ]]; then
            container_status="${line#CONTAINER_STATUS=}"
        elif [[ "$line" == "CONTAINER_END" ]]; then
            restore_single_container
            container_name=""
            network_mode=""
            restart_policy=""
            privileged=""
            mounts=()
            env_vars=()
            ports=()
            container_status=""
        elif [ $in_mounts -eq 1 ]; then
            mounts+=("$line")
        elif [ $in_env -eq 1 ]; then
            env_vars+=("$line")
        elif [ $in_ports -eq 1 ]; then
            ports+=("$line")
        fi
    done < "$containers_file"
    
    if [ -n "$container_name" ]; then
        restore_single_container
    fi
    
    rm -f "$containers_file"
    
    INFO "容器恢复完成: 成功 $restored_count, 失败 $failed_count"
    
    if [ $failed_count -gt 0 ]; then
        return 1
    else
        return 0
    fi
    
}

xy_media_reunzip() {
    running_container_id=""
    
    trap 'echo -e "\n${INFO} 检测到Ctrl+C，立即终止脚本"; exit 1' SIGINT
    
    FILE_OPTIONS=(
        "all.mp4"
        "115.mp4"
        "json.mp4"
        "短剧.mp4"
        "蓝光原盘.mp4"
        "config.mp4"
        "music.mp4"
    )
    
    FILE_DIRS=(
        "📺画质演示测试（4K，8K，HDR，Dolby） 动漫 每日更新 测试 电影 电视剧 纪录片 纪录片（已刮削） 综艺 音乐"
        "115"
        "json"
        "短剧"
        "ISO"
        "config"
        "Music"
    )

    cleanup() {
        INFO "Attempting cleanup..."

        local script_pid=$$
        
        if command -v pkill &>/dev/null; then
            pkill -TERM -P $script_pid 2>/dev/null || true
            sleep 1
            pkill -KILL -P $script_pid 2>/dev/null || true
        else
            if command -v ps &>/dev/null; then
                local child_pids=$(ps -o pid --no-headers --ppid $script_pid 2>/dev/null)
                if [ -n "$child_pids" ]; then
                    INFO "终止子进程: $child_pids"
                    for pid in $child_pids; do
                        kill -TERM $pid 2>/dev/null || true
                    done
                    sleep 1
                    for pid in $child_pids; do
                        kill -KILL $pid 2>/dev/null || true
                    done
                fi
            else
                WARN "无法终止子进程: ps和pkill命令均不可用"
            fi
        fi
        
        if [ -n "$running_container_id" ]; then
            INFO "Stopping running Docker container..."
            docker stop $running_container_id >/dev/null 2>&1 || true
            docker rm $running_container_id >/dev/null 2>&1 || true
        fi
        
        if [ -n "$img_mount" ] && mount | grep -q " ${img_mount} "; then
            INFO "Unmounting ${img_mount}..."
            umount "${img_mount}" || WARN "Failed to unmount ${img_mount}"
        fi
        
        INFO "Cleanup attempt finished."
        
        exit 1
    }
    trap cleanup EXIT SIGHUP SIGINT SIGTERM

    prepare_directories() {
        for file_to_download in "${files_to_process[@]}"; do
            local idx=-1
            for i in "${!FILE_OPTIONS[@]}"; do
                if [ "${FILE_OPTIONS[$i]}" = "$file_to_download" ]; then
                    idx=$i
                    break
                fi
            done
            
            if [ $idx -ge 0 ]; then
                local dir_names_str="${FILE_DIRS[$idx]}"
                if [ "$file_to_download" == "config.mp4" ]; then
                    INFO "删除旧的config目录: ${img_mount}/config"
                    rm -rf "${img_mount:?}/config" # Protect against empty vars
                else
                    IFS=' ' read -r -a dir_array <<< "$dir_names_str"
                    for dir_name_part in "${dir_array[@]}"; do
                        if [ -n "$dir_name_part" ]; then # Ensure not empty
                            INFO "删除旧的数据目录: ${img_mount}/xiaoya/${dir_name_part}"
                            rm -rf "${img_mount:?}/xiaoya/${dir_name_part:?}"
                        fi
                    done
                fi
            fi
        done
    }

    download_and_extract() {
        local file_to_download=$1
        INFO "处理文件: $file_to_download"
        
        local skip_download=false
        if [ -f "${source_dir}/${file_to_download}" ] && [ ! -f "${source_dir}/${file_to_download}.aria2" ]; then
            INFO "文件 ${file_to_download} 已存在且下载完成，跳过下载步骤"
            skip_download=true
        fi

        if update_ailg ailg/ggbond:latest; then
            INFO "ailg/ggbond:latest 镜像更新成功！"
        else
            ERROR "ailg/ggbond:latest 镜像更新失败，请检查网络后重新运行脚本！"
            return 1
        fi
        
        handle_interrupt() {
            INFO "检测到中断，正在清理..."
            
            if [ -n "$running_container_id" ]; then
                docker stop $running_container_id >/dev/null 2>&1 || true
                docker rm $running_container_id >/dev/null 2>&1 || true
                running_container_id=""
            fi
            
            local script_pid=$$
            
            if command -v pkill &>/dev/null; then
                pkill -TERM -P $script_pid 2>/dev/null || true
            else
                if command -v ps &>/dev/null; then
                    local child_pids=$(ps -o pid --no-headers --ppid $script_pid 2>/dev/null)
                    if [ -n "$child_pids" ]; then
                        INFO "终止子进程: $child_pids"
                        for pid in $child_pids; do
                            kill -TERM $pid 2>/dev/null || true
                        done
                    fi
                fi
            fi
            
            exit 1
        }
        
        trap handle_interrupt SIGINT SIGTERM
        
        if [ "$skip_download" = true ]; then
            running_container_id=$(docker run -d --rm --net=host \
                -v "${source_dir}:/source_temp_dir" \
                -v "${img_mount}:/dist" \
                ailg/ggbond:latest \
                bash -c "cd /source_temp_dir && \
                        echo '正在解压 ${file_to_download}...' && \
                        if [ \"$file_to_download\" = \"config.mp4\" ]; then \
                            7z x -aoa -bb1 -mmt=16 \"${file_to_download}\" -o\"/dist/\" ; \
                        else \
                            7z x -aoa -bb1 -mmt=16 \"${file_to_download}\" -o\"/dist/xiaoya\" ; \
                        fi")
            
            # 注意：docker wait 自身的退出码恒为 0，容器真实退出码要靠标准输出取值
            if [ -z "$running_container_id" ]; then
                extract_status=1
                ERROR "解压容器创建失败（docker run 未返回容器 ID）"
            else
                extract_status=$(docker wait "$running_container_id" 2>/dev/null) || extract_status=1
                [ -z "$extract_status" ] && extract_status=1
                if [ "$extract_status" != "0" ]; then
                    ERROR "解压容器退出码 $extract_status，尾部日志："
                    docker logs --tail 30 "$running_container_id" 2>&1 | sed 's/^/    /' || true
                fi
            fi
            running_container_id=""
        else
            running_container_id=$(docker run -d --rm --net=host \
                -v "${source_dir}:/source_temp_dir" \
                -v "${img_mount}:/dist" \
                ailg/ggbond:latest \
                bash -c "cd /source_temp_dir && \
                        echo '正在下载 ${file_to_download}...' && \
                        aria2c -o \"${file_to_download}\" --auto-file-renaming=false --allow-overwrite=true -c -x6 --no-proxy=\"*\" \"${xiaoya_addr}/d/元数据/${file_to_download}\" && \
                        echo '正在解压 ${file_to_download}...' && \
                        if [ \"$file_to_download\" = \"config.mp4\" ]; then \
                            7z x -aoa -bb1 -mmt=16 \"${file_to_download}\" -o\"/dist/\" ; \
                        else \
                            7z x -aoa -bb1 -mmt=16 \"${file_to_download}\" -o\"/dist/xiaoya\" ; \
                        fi")
            
            # 注意：docker wait 自身的退出码恒为 0，容器真实退出码要靠标准输出取值
            if [ -z "$running_container_id" ]; then
                extract_status=1
                ERROR "解压容器创建失败（docker run 未返回容器 ID）"
            else
                extract_status=$(docker wait "$running_container_id" 2>/dev/null) || extract_status=1
                [ -z "$extract_status" ] && extract_status=1
                if [ "$extract_status" != "0" ]; then
                    ERROR "解压容器退出码 $extract_status，尾部日志："
                    docker logs --tail 30 "$running_container_id" 2>&1 | sed 's/^/    /' || true
                fi
            fi
            running_container_id=""
        fi
        
        trap cleanup EXIT SIGHUP SIGINT SIGTERM
        
        if [ $extract_status -eq 0 ]; then
            INFO "√ $file_to_download 处理成功."
            return 0
        else
            ERROR "× $file_to_download 处理失败."
            return 1
        fi
    }

    get_remote_file_sizes() {
        local files_to_check=("$@")
        local total_size_bytes=0
        
        for file_to_check in "${files_to_check[@]}"; do
            INFO "获取远程文件 $file_to_check 的大小..."
            local remote_file_url="${xiaoya_addr}/d/元数据/${file_to_check}"
            local remote_size=0
            local attempts=0
            local max_attempts=3
            
            while [ $attempts -lt $max_attempts ]; do
                let attempts+=1
                INFO "尝试 $attempts/$max_attempts 获取 $file_to_check 的远程大小"
                remote_size=$(curl -sL -D - --max-time 10 "$remote_file_url" | grep -i "Content-Length" | awk '{print $2}' | tr -d '\r' | tail -n1)
                
                if [[ "$remote_size" =~ ^[0-9]+$ ]] && [ "$remote_size" -gt 10000000 ]; then
                    INFO "成功获取 $file_to_check 的远程大小: $remote_size 字节"
                    break
                else
                    WARN "获取 $file_to_check 的远程大小失败 (得到 '$remote_size')，尝试 $attempts/$max_attempts"
                    if [ $attempts -lt $max_attempts ]; then
                        sleep 2
                    fi
                    remote_size=0
                fi
            done
            if [ "$remote_size" -eq 0 ]; then
                ERROR "无法获取 $file_to_check 的远程大小"
                exit 1
            fi
            
            total_size_bytes=$((total_size_bytes + remote_size))
            if [ -f "${source_dir}/${file_to_check}" ]; then
                local local_size_bytes=$(stat -c%s "${source_dir}/${file_to_check}")
                if [ "$remote_size" -ne "$local_size_bytes" ]; then
                INFO "本地文件 $file_to_check 大小($local_size_bytes 字节)与远程文件大小($remote_size 字节)不一致，需要重新下载"
                rm -f "${source_dir}/${file_to_check}"
                fi
            fi
        done

        total_size_gb=$((total_size_bytes / 1024 / 1024 / 1024 + 5))
        INFO "所有选定文件所需总大小为: $total_size_gb GB"
    }

    media_reunzip_main() {
        if [[ $st_gbox =~ "未安装" ]]; then
            ERROR "请先安装G-Box，再执行本安装！"
            main_menu
            return
        fi

        WARN "当前此功能只适配4.9版本的emby，如果是4.8版的不要用此功能更新config"
        WARN "可以用此功能更新4.8版emby的其他元数据，不要更新config,否则会emby无法启动!"
        WARN "如果用此功能更新4.8版config之外的元数据，需要自己手动添加媒体库后扫描媒体库完成更新和入库！"
        read -p "是否继续? (y/n): " confirm_continue
        if [[ ! "$confirm_continue" =~ ^[Yy]$ ]]; then
            main_menu
            return
        fi

        mount_img || exit 1
        
        INFO "当前挂载模式: $mount_type"
        if [ -n "${emby_name}" ]; then
            if ! docker stop "${emby_name}" > /dev/null 2>&1; then
                WARN "停止容器 ${emby_name} 失败"
                exit 1
            fi
        fi
        [ -z "${config_dir}" ] && get_config_path

        if [ -s $config_dir/docker_address.txt ]; then
            xiaoya_addr=$(head -n1 $config_dir/docker_address.txt)
        else
            echo "请先配置 $config_dir/docker_address.txt，以便获取docker 地址"
            exit
        fi   
        if ! curl -siL --max-time 20 "${xiaoya_addr}/d/README.md" | grep -v 302 | grep -q "x-oss-"; then
            ERROR "无法连接到小雅alist: $xiaoya_addr"
            exit 1
        fi
        
        docker_addr="$xiaoya_addr"
        
        echo -e "\n请选择要重新下载和解压的文件:"
        
        if [[ "$mount_type" == "config" ]]; then
            WARN "当前为config镜像挂载模式，只能选择 config.mp4 文件"
        elif [[ "$mount_type" == "media" ]]; then
            WARN "当前为媒体库镜像挂载模式，不能选择 config.mp4 文件"
        fi
        
        selected_status=()
        for ((i=0; i<${#FILE_OPTIONS[@]}; i++)); do
            selected_status[i]=0
        done
        
        while true; do
            for index in "${!FILE_OPTIONS[@]}"; do
                local file_opt="${FILE_OPTIONS[$index]}"
                local status_char="×"; local color="$Red"
                local disabled=""
                
                if [[ "$mount_type" == "config" && "$file_opt" != "config.mp4" ]]; then
                    status_char="❌"; color="$Red"
                    disabled=" (不可选择)"
                elif [[ "$mount_type" == "media" && "$file_opt" == "config.mp4" ]]; then
                    status_char="❌"; color="$Red"
                    disabled=" (不可选择)"
                elif [ "${selected_status[$index]}" -eq 1 ]; then 
                    status_char="√"; color="$Green"
                fi
                
                printf "[ %-1d ] ${color}[%s] %s${NC}%s\n" $((index + 1)) "$status_char" "$file_opt" "$disabled"
            done
            printf "[ 0 ] 确认并继续\n"
            
            local select_input
            read -t 60 -erp "请输入序号(0-${#FILE_OPTIONS[@]})，可用逗号分隔多选，或按Ctrl+C退出: " select_input || {
                echo ""
                INFO "等待输入超时，请重新输入或按Ctrl+C退出"
                continue
            }
            
            if [[ "$select_input" == "0" ]]; then
                local count_selected=0
                for ((i=0; i<${#selected_status[@]}; i++)); do
                    if [ "${selected_status[$i]}" -eq 1 ]; then 
                        let count_selected+=1
                    fi
                done
                if [ $count_selected -eq 0 ]; then 
                    ERROR "至少选择一个文件"
                else 
                    break
                fi
                continue
            fi
            
            select_input=${select_input//，/,}
            
            IFS=',' read -ra select_nums <<< "$select_input"
            
            for select_num in "${select_nums[@]}"; do
                select_num=$(echo "$select_num" | tr -d ' ')
                
                if [[ "$select_num" =~ ^[0-9]+$ ]]; then
                    if [ "$select_num" -ge 1 ] && [ "$select_num" -le ${#FILE_OPTIONS[@]} ]; then
                        idx=$((select_num-1))
                        local file_to_select="${FILE_OPTIONS[$idx]}"
                        
                        local selection_valid=true
                        if [[ "$mount_type" == "config" && "$file_to_select" != "config.mp4" ]]; then
                            ERROR "配置镜像模式下只能选择 config.mp4 文件"
                            selection_valid=false
                        elif [[ "$mount_type" == "media" && "$file_to_select" == "config.mp4" ]]; then
                            ERROR "媒体库镜像模式下不能选择 config.mp4 文件"
                            selection_valid=false
                        fi
                        
                        if [ "$selection_valid" = true ]; then
                            selected_status[$idx]=$((1 - selected_status[$idx]))
                            if [ "${selected_status[$idx]}" -eq 1 ]; then
                                INFO "已选择: ${FILE_OPTIONS[$idx]}"
                            else
                                INFO "已取消选择: ${FILE_OPTIONS[$idx]}"
                            fi
                        fi
                    else 
                        ERROR "无效序号: $select_num，请输入1-${#FILE_OPTIONS[@]}之间的数字"
                    fi
                else 
                    ERROR "无效输入: $select_num，请输入数字"
                fi
            done
        done
        
        files_to_process=()
        for index in "${!FILE_OPTIONS[@]}"; do
            if [ "${selected_status[$index]}" -eq 1 ]; then
                files_to_process+=("${FILE_OPTIONS[$index]}")
            fi
        done
        
        INFO "将处理以下文件: ${files_to_process[*]}"
        
        while true; do
            read -t 60 -erp "请输入临时存放下载文件的目录（默认：${GBOX_TMP}/xy_reunzip_source）: " source_dir || {
                echo ""
                INFO "等待输入超时，请重新输入或按Ctrl+C退出"
                continue
            }
            source_dir=${source_dir:-${GBOX_TMP}/xy_reunzip_source}
            check_path "$source_dir"
            
            get_remote_file_sizes "${files_to_process[@]}"

            if check_space "$source_dir" "$total_size_gb"; then
                break
            else
                read -t 60 -erp "是否选择其他目录? (y/n): " choose_another || {
                    echo ""
                    INFO "等待输入超时，默认选择其他目录"
                    choose_another="y"
                }
                if [[ ! "$choose_another" =~ ^[Yy]$ ]]; then
                    ERROR "由于空间不足，脚本终止"
                    exit 1
                fi
            fi
        done

        prepare_directories
        
        required_intermediate_gb=$(awk "BEGIN {printf \"%.0f\", $total_size_gb * 1.5}")
        
        if ! check_space "$img_mount" "$required_intermediate_gb"; then
            WARN "${img_path}镜像空间不足，请在一键脚本主菜单选择X再选择6对其扩容后重试！"
            exit 1
        fi

        
        for file_to_process in "${files_to_process[@]}"; do
            if ! download_and_extract "$file_to_process"; then
                ERROR "文件 $file_to_process 处理失败，请手动删除${source_dir}/${file_to_process}文件"
            else
                rm -f "${source_dir}/${file_to_process}"
            fi
        done
        
        INFO "所有文件处理完成"
        umount "$img_mount" && INFO "镜像卸载完成" || WARN "卸载 $img_mount 失败"
        [ -n "${emby_name}" ] && docker start "${emby_name}" || INFO "容器 ${emby_name} 未启动"
        
        INFO "脚本执行完成"
    }
    media_reunzip_main "$@"
}

setup_colors

export Blue Green Red Yellow NC INFO ERROR WARN


get_docker0_ip() {
    if command -v ifconfig > /dev/null 2>&1; then
        docker0=$(ifconfig docker0 | awk '/inet / {print $2}' | sed 's/addr://')
    else
        docker0=$(ip addr show docker0 | awk '/inet / {print $2}' | cut -d '/' -f 1)
    fi
    echo "$docker0"
}

wait_emby_start() {
    local container_name="$1"
    local TARGET_LOG_LINE_SUCCESS="All entry points have started"
    local start_time=$(date +%s)
    
    INFO "等待Emby容器 ${container_name} 启动..."
    while true; do
        local line=$(docker logs "$container_name" 2>&1 | tail -n 10)
        echo -e "$line"
        local current_time=$(date +%s)
        local elapsed_time=$((current_time - start_time))
        
        if [[ "$line" == *"$TARGET_LOG_LINE_SUCCESS"* ]] && [ "$elapsed_time" -gt 10 ]; then
            INFO "Emby容器 ${container_name} 启动成功！"
            return 0
        fi
        
        if [ "$elapsed_time" -gt 900 ]; then
            WARN "Emby容器 ${container_name} 未正常启动超时 15 分钟！"
            return 1
        fi
        sleep 8
    done
}

wait_gbox_start() {
    local container_name="$1"
    local TARGET_LOG_LINE_SUCCESS="load storages completed"
    local start_time=$(date +%s)
    local timeout=600  # 10分钟超时
    
    INFO "等待G-Box容器 ${container_name} 启动..."
    
    # 原实现用 `kill -USR1 $$` 跳出管道等待，但全仓库没有注册 USR1/USR2 的 trap，
    # 管道子 shell 里的 $$ 仍是主脚本 PID，信号默认动作是终止进程 ——
    # 表现就是"打印启动成功后脚本自己消失"，后续接网络/写 emby_server.txt 全不执行。
    # 改为轮询日志文件，不再依赖任何信号。
    local elapsed=0 next_report=30
    while :; do
        if docker exec "$container_name" sh -c "grep -q '$TARGET_LOG_LINE_SUCCESS' /opt/alist/log/alist.log" >/dev/null 2>&1; then
            INFO "G-Box容器 ${container_name} 启动成功！"
            return 0
        fi
        
        elapsed=$(( $(date +%s) - start_time ))
        
        if [ "$elapsed" -ge "$timeout" ]; then
            WARN "G-Box容器 ${container_name} 未正常启动超时 10 分钟！"
            docker exec "$container_name" sh -c 'tail -n 8 /opt/alist/log/alist.log' 2>&1 | sed 's/^/    /' || true
            return 1
        fi
        
        if [ "$elapsed" -ge "$next_report" ]; then
            INFO "仍在等待启动... (已等待 ${elapsed}s)"
            next_report=$((next_report + 30))
        fi
        
        sleep 3
    done
    
    return 1
}

# 确保 runlike 工具就绪：缓存命中直接复用，否则按当前架构下载
# 成功后把二进制绝对路径写入全局变量 RUNLIKE_BIN
ensure_runlike() {
    local arch os_type runlike_binary runlike_url temp_dir
    arch=$(uname -m)
    os_type=$(uname -s | tr '[:upper:]' '[:lower:]')

    case "${arch}" in
        x86_64|amd64)  arch="amd64"  ;;
        aarch64|arm64) arch="arm64"  ;;
        armv7l|armv7)  arch="armv7"  ;;
        *)
            ERROR "不支持的架构: ${arch}"
            return 1
            ;;
    esac

    runlike_binary="runlike-${os_type}-${arch}"
    runlike_url="${AILG_BASE}/${runlike_binary}"
    # 使用 /etc/.gbox 目录，避免 /tmp 目录权限问题
    temp_dir="/etc/.gbox"
    [ ! -d "$temp_dir" ] && mkdir -p "$temp_dir"

    if [ ! -s "${temp_dir}/${runlike_binary}" ]; then
        INFO "正在下载 runlike 工具（最多等 120 秒）..."
        if ! curl -sSLf --max-time 120 -o "${temp_dir}/${runlike_binary}.part" "${runlike_url}"; then
            rm -f "${temp_dir}/${runlike_binary}.part"
            ERROR "下载 runlike 失败，请检查网络后重试！"
            return 1
        fi
        mv -f "${temp_dir}/${runlike_binary}.part" "${temp_dir}/${runlike_binary}"
    fi

    if ! chmod +x "${temp_dir}/${runlike_binary}" 2>/dev/null; then
        ERROR "runlike 无法执行，请检查 ${temp_dir} 目录权限！"
        return 1
    fi

    RUNLIKE_BIN="${temp_dir}/${runlike_binary}"
    return 0
}

emby_close_6908_port() {
    echo -e "${Yellow}此功能关闭 6908 访问是通过将 Emby 设置为桥接模式并取消端口映射，非防火墙屏蔽！！！${Font}"
    echo -e "${Yellow}如果您使用此功能关闭 6908 访问，那您无法再使用浏览器访问 6908 端口使用 Emby！！！${Font}"
    echo -e "${Yellow}如果您需要访问 Emby 并且走服务端流量，可以访问 2347 端口，此端口与 6908 逻辑一致！！！${Font}"
    echo -e "${Yellow}正常使用依旧是访问 2345 端口即可愉快观影！！！${Font}"
    echo -e "${Yellow}此功能移植自DDSREM大佬的脚本，特此感谢DDSREM！${Font}"
    
    local OPERATE
    while true; do
        INFO "是否继续操作 [Y/n]（默认 Y）"
        read -erp "OPERATE:" OPERATE
        [[ -z "${OPERATE}" ]] && OPERATE="y"
        if [[ ${OPERATE} == [YyNn] ]]; then
            break
        else
            ERROR "非法输入，请输入 [Y/n]"
        fi
    done
    if [[ "${OPERATE}" == [Nn] ]]; then
        return 0
    fi

    get_config_path
    local gbox_name="$docker_name"
    local config_dir="$config_dir"
    
    local emby_name="$(docker ps -a -q | while read container_id; do
        if docker inspect --format '{{ range .Mounts }}{{ println .Source .Destination }}{{ end }}' "$container_id" | grep -qE "/xiaoya$ /media|\.img /media\.img"; then
            image_name=$(docker inspect --format '{{.Config.Image}}' "$container_id")
            if [[ "$image_name" == *"emby"* ]]; then
                container_name=$(docker ps -a --format '{{.Names}}' --filter "id=$container_id")
                echo "$container_name"
                break
            fi
        fi
    done | head -n1)"
    
    emby_name=${emby_name:-emby}
    
    INFO "检测到G-Box容器: ${gbox_name}"
    INFO "检测到Emby容器: ${emby_name}"
    INFO "使用配置目录: ${config_dir}"

    local NETWORK_NAME="only_for_emby"
    local SUBNET_CANDIDATES=("10.250.0.0/24" "10.250.1.0/24" "10.250.2.0/24" "10.251.0.0/24")
    local AVAILABLE_SUBNET ENBY_IP GATEWAY
    
    if docker network inspect "$NETWORK_NAME" > /dev/null 2>&1; then
        local CONTAINERS=$(docker network inspect -f '{{range .Containers}}{{.Name}} {{end}}' "$NETWORK_NAME")
        if [ -n "$CONTAINERS" ]; then
            INFO "以下容器正在使用该网络，将被强制断开:"
            INFO "$CONTAINERS"
            for container in $CONTAINERS; do
                INFO "正在断开容器 $container ..."
                docker network disconnect -f "$NETWORK_NAME" "$container"
            done
        fi
        docker network rm "$NETWORK_NAME"
        INFO "旧 ${NETWORK_NAME} 网络已删除"
    fi

    for subnet in "${SUBNET_CANDIDATES[@]}"; do
        local conflict=0
        local existing_networks config
        existing_networks=$(docker network ls --quiet)
        for net_id in $existing_networks; do
            config=$(docker network inspect "$net_id" --format '{{range .IPAM.Config}}{{.Subnet}}{{end}}')
            if [ "$config" = "$subnet" ]; then
                conflict=1
                break
            fi
        done
        if [ "$conflict" -eq 0 ]; then
            AVAILABLE_SUBNET="$subnet"
            break
        fi
    done
    
    if [ -z "$AVAILABLE_SUBNET" ]; then
        ERROR "所有候选子网均已被占用，请手动删除冲突的子网"
        return 1
    fi
    
    GATEWAY="${AVAILABLE_SUBNET//0\/24/1}"
    ENBY_IP="${AVAILABLE_SUBNET//0\/24/100}"
    
    INFO "正在创建网络 $NETWORK_NAME，使用子网 $AVAILABLE_SUBNET，网关 $GATEWAY..."
    docker network create \
        --driver bridge \
        --subnet "$AVAILABLE_SUBNET" \
        --gateway "$GATEWAY" \
        "$NETWORK_NAME"
    INFO "网络 $NETWORK_NAME 创建成功！"

    # runlike 工具就绪（缓存复用）
    ensure_runlike || return 1

    INFO "获取 ${emby_name} 容器信息中..."
    if ! "${RUNLIKE_BIN}" -p --vid "${emby_name}" > "${GBOX_TMP}/container_update_${emby_name}_$$"; then
        ERROR "提取容器配置失败！"
        return 1
    fi
    
    INFO "更改 Emby 为 only_for_emby 模式并取消端口映射中..."
    if grep -q 'network=host' "${GBOX_TMP}/container_update_${emby_name}_$$"; then
        INFO "更改 host 网络模式为 only_for_emby 模式"
        sed -i "s/network=host/network=only_for_emby --ip=${ENBY_IP}/" "${GBOX_TMP}/container_update_${emby_name}_$$"
    elif grep -q 'network=only_for_emby' "${GBOX_TMP}/container_update_${emby_name}_$$"; then
        INFO "重新配置 only_for_emby 网络模式"
        sed -i "s/network=bridge/network=only_for_emby --ip=${ENBY_IP}/" "${GBOX_TMP}/container_update_${emby_name}_$$"
    else
        INFO "添加 only_for_emby 网络模式"
        sed -i "s/name=${emby_name}/name=${emby_name} --network=only_for_emby --ip=${ENBY_IP}/" "${GBOX_TMP}/container_update_${emby_name}_$$"
    fi
    
    if grep -q '6908:6908' "${GBOX_TMP}/container_update_${emby_name}_$$"; then
        INFO "关闭 6908 端口映射"
        sed -i '/-p 6908:6908/d' "${GBOX_TMP}/container_update_${emby_name}_$$"
    fi
    
    local docker0 xiaoya_host
    docker0=$(get_docker0_ip)
    xiaoya_host=$(ip route get 223.5.5.5 | grep -oE 'src [0-9.]+' | grep -oE '[0-9.]+' | head -1) 
    
    INFO "更改容器 host 配置"
    local tpl="${GBOX_TMP}/container_update_${emby_name}_$$"
    sed -i "s/--add-host xiaoya.host.*/--add-host xiaoya.host:${xiaoya_host} \\\/" "$tpl"
    
    # 改写结果必须逐项校验再动手删容器：
    # sed 在找不到匹配时同样返回 0，不校验就会拿"根本没改过"的模板把原容器删掉重建，
    # 结果 6908 依旧开着、only_for_emby 也没接上，而用户以为功能生效了
    local tpl_bad=0
    grep -q "only_for_emby" "$tpl" || { ERROR "模板未写入 only_for_emby 网络"; tpl_bad=1; }
    grep -q "6908:6908" "$tpl" && { ERROR "模板中 6908 端口映射未被移除"; tpl_bad=1; }
    grep -q -- "--add-host xiaoya.host:" "$tpl" || { ERROR "模板中 xiaoya.host 解析未被改写"; tpl_bad=1; }
    if [ "$tpl_bad" -ne 0 ]; then
        ERROR "改写校验未通过，已中止。Emby 容器未做任何改动。"
        ERROR "改写后的模板保留在：$tpl"
        return 1
    fi
    
    # 回滚点：不直接 rm。先把原容器改名挪开，等新容器成功起来再删；
    # 新容器创建失败时把旧容器改回来启动，避免"旧的没了、新的没起来"
    local rollback_name="${emby_name}__bak_$$"
    local renamed=0
    docker rename "${emby_name}" "$rollback_name" > /dev/null 2>&1 && renamed=1
    local stop_target="${emby_name}"
    [ "$renamed" -eq 1 ] && stop_target="$rollback_name"
    
    if ! docker stop "$stop_target" > /dev/null 2>&1; then
        if ! docker kill "$stop_target" > /dev/null 2>&1; then
            ERROR "停止 ${emby_name} 容器失败！"
            [ "$renamed" -eq 1 ] && docker rename "$rollback_name" "$emby_name" > /dev/null 2>&1
            return 1
        fi
    fi
    INFO "停止 ${emby_name} 容器成功！"
    
    if [ "$renamed" -eq 0 ]; then
        if ! docker rm --force "${emby_name}" > /dev/null 2>&1; then
            ERROR "删除 ${emby_name} 容器失败！"
            return 1
        fi
    fi
    
    # remove any attach flags produced by runlike (e.g. '-a STDOUT') because docker rejects combining -a and -d
    sed -r -i 's/ -a [^[:space:]]+//g; s/ --attach [^[:space:]]+//g' "$tpl"
    if bash "$tpl"; then
        rm -f "$tpl"
        [ "$renamed" -eq 1 ] && docker rm --force "$rollback_name" > /dev/null 2>&1
        wait_emby_start "$emby_name"
    else
        ERROR "创建 ${emby_name} 容器失败！"
        if [ "$renamed" -eq 1 ]; then
            ERROR "正在回滚到原容器 ..."
            if docker rename "$rollback_name" "$emby_name" > /dev/null 2>&1 && docker start "$emby_name" > /dev/null 2>&1; then
                INFO "已回滚为原容器，6908 端口保持原状"
            else
                ERROR "回滚失败，原容器名为 ${rollback_name}，请手动执行：docker rename ${rollback_name} ${emby_name} && docker start ${emby_name}"
            fi
        fi
        return 1
    fi
    
    local gbox_network_mode=$(docker inspect -f '{{.HostConfig.NetworkMode}}' "${gbox_name}")
    if [[ "$gbox_network_mode" == "bridge" ]]; then
        INFO "G-Box容器使用bridge网络模式，自动加入 only_for_emby 网络中..."
        docker network connect only_for_emby "${gbox_name}"
    elif [[ "$gbox_network_mode" == "host" ]]; then
        INFO "G-Box容器使用host网络模式，无需额外网络配置"
    else
        INFO "G-Box容器使用 ${gbox_network_mode} 网络模式，尝试连接到 only_for_emby 网络..."
        docker network connect only_for_emby "${gbox_name}" 2>/dev/null || WARN "无法将G-Box容器连接到 only_for_emby 网络"
    fi
    
    local new_config="http://$ENBY_IP:6908"
    local config_file="${config_dir}/emby_server.txt"
    local need_restart=false
    
    if [[ ! -f "$config_file" ]] || [[ "$(cat "$config_file" 2>/dev/null)" != "$new_config" ]]; then
        INFO "配置 emby_server.txt 文件中"
        echo "$new_config" > "$config_file"
        chown -R 0:0 "$config_file" 2>/dev/null || true
        need_restart=true
        INFO "emby_server.txt 配置已更新"
    else
        INFO "emby_server.txt 配置无需更新，内容相同"
    fi
    
    if [[ "$need_restart" == "true" ]]; then
        INFO "重启G-Box容器"
        docker restart "${gbox_name}"
        wait_gbox_start "$gbox_name"
    else
        INFO "G-Box容器无需重启，配置未变更"
    fi
    
    INFO "关闭 Emby 6908 端口完成！"
    INFO "现在只能通过 2345 端口访问 Emby，6908 端口已被屏蔽！"
}


cleanup_invalid_loops() {
    local img_path="$1"
    INFO "开始清理无效的loop设备绑定..." >&2
    
    local protected_loops=""
    
    if [ -n "$img_path" ]; then
        local img_dir=$(dirname "$img_path")
        local loop_file="$img_dir/.loop"
        
        if [ -f "$loop_file" ]; then
            local media_loop=$(grep "^media " "$loop_file" 2>/dev/null | awk '{print $2}')
            local config_loop=$(grep "^config " "$loop_file" 2>/dev/null | awk '{print $2}')
            
            if [ -n "$media_loop" ]; then
                protected_loops="$protected_loops $media_loop"
                INFO "保护media loop设备: $media_loop (来自 $loop_file)" >&2
            fi
            if [ -n "$config_loop" ]; then
                protected_loops="$protected_loops $config_loop"
                INFO "保护config loop设备: $config_loop (来自 $loop_file)" >&2
            fi
        else
            INFO "未找到.loop文件: $loop_file" >&2
        fi
    else
        INFO "未提供img_path参数，跳过保护检查" >&2
    fi
    
    local loop_devices=$(losetup -a)
    local cleaned_count=0
    
    # 用进程替换而不是管道：管道会开子 shell，cleaned_count 的累加在父 shell 里恒为 0，
    # 清理成功了也永远报"未发现需要清理"
    while IFS= read -r line; do
        if [ -z "$line" ]; then
            continue
        fi
        
        local loop_device=$(echo "$line" | cut -d: -f1)
        local back_file=""
        
        local is_protected=false
        for protected_loop in $protected_loops; do
            if [ "$loop_device" = "$protected_loop" ]; then
                is_protected=true
                break
            fi
        done
        
        if [ "$is_protected" = true ]; then
            INFO "跳过受保护的loop设备: $loop_device" >&2
            continue
        fi
        
        if echo "$line" | grep -q "("; then
            back_file=$(echo "$line" | sed 's/.*(\([^)]*\)).*/\1/')
        else
            back_file=$(echo "$line" | awk '{print $NF}')
        fi
        
        local should_cleanup=false
        
        if [ "$back_file" = "/" ]; then
            should_cleanup=true
            INFO "发现绑定到根目录的loop设备: $loop_device" >&2
        elif [[ "$back_file" =~ ^/[^/]*\.img$ ]] && [ "$back_file" != "/config.img" ] && [ "$back_file" != "/media.img" ]; then
            should_cleanup=true
            INFO "发现无效绑定的loop设备: $loop_device -> $back_file" >&2
        fi
        
        if [ "$should_cleanup" = true ]; then
            INFO "正在清理loop设备: $loop_device" >&2
            
            if umount -l "$loop_device" 2>/dev/null; then
                INFO "成功卸载: $loop_device" >&2
            else
                INFO "卸载失败或未挂载: $loop_device" >&2
            fi
            
            if losetup -d "$loop_device" 2>/dev/null; then
                if ! losetup -a | grep -q "^$loop_device:"; then
                    INFO "成功解除绑定: $loop_device" >&2
                    cleaned_count=$((cleaned_count + 1))
                else
                    WARN "解除绑定命令执行成功但设备仍存在: $loop_device" >&2
                fi
            else
                WARN "解除绑定失败: $loop_device" >&2
            fi
        fi
        
    done < <(printf '%s\n' "$loop_devices")
    
    if [ "$cleaned_count" -gt 0 ]; then
        INFO "清理完成，共清理了 $cleaned_count 个无效的loop设备" >&2
    else
        INFO "未发现需要清理的无效loop设备" >&2
    fi
}

get_loop_from_state_file() {
    local img_file="$1"
    local img_dir=$(dirname "$img_file")
    local img_name=$(basename "$img_file")
    local state_file=""
    
    if [[ "$img_name" =~ ^emby-ailg.*\.img$ ]]; then
        state_file="$img_dir/.loop"
    elif [[ "$img_name" =~ ^emby-config.*\.img$ ]]; then
        state_file="$img_dir/.loop"
    else
        return 1
    fi
    
    if [ -f "$state_file" ]; then
        local img_type=""
        local img_name=$(basename "$img_file")
        
        if [[ "$img_name" =~ ^emby-ailg.*\.img$ ]]; then
            img_type="media"
        elif [[ "$img_name" =~ ^emby-config.*\.img$ ]]; then
            img_type="config"
        else
            return 1
        fi
        
        local recorded_loop=$(grep "^$img_type " "$state_file" | awk '{print $2}')
        if [ -n "$recorded_loop" ]; then
            echo "$recorded_loop"
            return 0
        fi
    fi
    
    return 1
}

update_loop_state_file() {
    local img_file="$1"
    local loop_device="$2"
    local img_dir=$(dirname "$img_file")
    local img_name=$(basename "$img_file")
    local state_file=""
    
    if [[ "$img_name" =~ ^emby-ailg.*\.img$ ]]; then
        state_file="$img_dir/.loop"
    elif [[ "$img_name" =~ ^emby-config.*\.img$ ]]; then
        state_file="$img_dir/.loop"
    else
        ERROR "不支持的镜像文件类型: $img_name"
        return 1
    fi
    
    mkdir -p "$img_dir"
    
    local img_type=""
    local img_name=$(basename "$img_file")
    
    if [[ "$img_name" =~ ^emby-ailg.*\.img$ ]]; then
        img_type="media"
    elif [[ "$img_name" =~ ^emby-config.*\.img$ ]]; then
        img_type="config"
    else
        ERROR "不支持的镜像文件类型: $img_name"
        return 1
    fi
    
    local temp_file=$(mktemp)
    local updated=false
    
    if [ -f "$state_file" ]; then
        while IFS= read -r line; do
            if [[ "$line" =~ ^$img_type\  ]]; then
                echo "$img_type $loop_device $img_file" >> "$temp_file"
                updated=true
            else
                echo "$line" >> "$temp_file"
            fi
        done < "$state_file"
    fi
    
    if [ "$updated" = false ]; then
        echo "$img_type $loop_device $img_file" >> "$temp_file"
    fi
    
    mv "$temp_file" "$state_file"
    INFO "已更新状态文件: $state_file -> $img_type: $loop_device" >&2
}

check_loop_binding() {
    local img_file="$1"
    local loop_device="$2"
    
    local binding_info=$(losetup -a | grep "^$loop_device:")
    if [ -n "$binding_info" ]; then
        local bound_file=""
        
        if echo "$binding_info" | grep -q "("; then
            bound_file=$(echo "$binding_info" | sed 's/.*(\([^)]*\)).*/\1/')
        else
            bound_file=$(echo "$binding_info" | awk '{print $NF}')
        fi
        
        if [ "$bound_file" = "$img_file" ]; then
            return 0  # 已正确绑定
        fi
    fi
    
    return 1  # 未绑定或绑定错误
}

smart_bind_loop_device() {
    local img_file="$1"
    local offset="${2:-10000000}"
    
    if [ ! -f "$img_file" ]; then
        ERROR "img文件不存在: $img_file"
        return 1
    fi
    
    INFO "开始智能绑定loop设备: $img_file" >&2
    
    # 先清理无效的loop设备
    # 必须把当前 img 传进去：不传的话 protected_loops 为空，
    # .loop 状态文件一旦丢失，正在播放的 img 会被 umount -l + losetup -d 直接摘掉
    cleanup_invalid_loops "$img_file"
    
    # 尝试从状态文件获取loop设备号
    
    local loop_device=""
    if loop_device=$(get_loop_from_state_file "$img_file"); then
        INFO "从状态文件获取到loop设备: $loop_device" >&2
        
        if check_loop_binding "$img_file" "$loop_device"; then
            INFO "loop设备 $loop_device 已正确绑定到 $img_file" >&2
            echo "$loop_device"
            return 0
        else
            INFO "loop设备 $loop_device 未正确绑定，尝试重新绑定" >&2
            INFO "清理loop设备 $loop_device 的现有绑定" >&2
            umount -l "$loop_device" 2>/dev/null
            if losetup -d "$loop_device" 2>/dev/null; then
                if ! losetup -a | grep -q "^$loop_device:"; then
                    INFO "成功清理loop设备: $loop_device" >&2
                else
                    WARN "清理命令执行成功但设备仍存在: $loop_device" >&2
                fi
            else
                WARN "清理loop设备失败: $loop_device" >&2
            fi
            
            if losetup -o "$offset" "$loop_device" "$img_file"; then
                INFO "成功重新绑定loop设备: $loop_device -> $img_file" >&2
                update_loop_state_file "$img_file" "$loop_device"
                echo "$loop_device"
                return 0
            else
                INFO "重新绑定失败，将获取新的loop设备" >&2
            fi
        fi
    fi
    
    local existing_loop=""
    if losetup -a | grep -q "("; then
        existing_loop=$(losetup -a | grep "($img_file)" | head -n1 | cut -d: -f1)
    else
        existing_loop=$(losetup -a | grep " $img_file" | head -n1 | cut -d: -f1)
    fi
    if [ -n "$existing_loop" ]; then
        INFO "发现已有loop设备绑定到此img文件: $existing_loop" >&2
        update_loop_state_file "$img_file" "$existing_loop"
        echo "$existing_loop"
        return 0
    fi
    
    loop_device=$(losetup -f)
    if [ -z "$loop_device" ]; then
        ERROR "无法获取可用的loop设备"
        return 1
    fi
    
    if [ ! -e "$loop_device" ]; then
        local loop_num=$(echo "$loop_device" | grep -o '[0-9]\+$')
        if ! mknod "$loop_device" b 7 "$loop_num" 2>/dev/null; then
            ERROR "无法创建loop设备: $loop_device"
            return 1
        fi
    fi
    
    if losetup -o "$offset" "$loop_device" "$img_file"; then
        INFO "成功绑定loop设备: $loop_device -> $img_file" >&2
        update_loop_state_file "$img_file" "$loop_device"
        echo "$loop_device"
        return 0
    else
        ERROR "绑定loop设备失败: $loop_device -> $img_file" >&2
        return 1
    fi
}

# ——— 官方直连探测：只看实测结果，不靠 IP 归属猜测 ———

# GitHub 官方域名能否直连
# 判据与 install.sh 的 probe_http 完全对齐：15 秒内必须把真实脚本拉到 >100KB
# 只看 200 不够 —— 国内常见"连得上但只有几 KB/s"，其后拉 147KB 一样超时
# 301/302 也不算通（常是被劫持或运营商插页）
# 要求 3 次里至少 2 次达标：实测国内链路常出现"1 次通、2 次 000"，
# 只要有一次成功就判可用，会把后续真正拉文件直接推下悬崖
check_github_direct() {
    local url="${GBOX_PROBE_URL:-https://raw.githubusercontent.com/tgszy/gbox-lite/main/scripts/xy_ailg.sh}"
    local try=1 ok=0 out code size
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

# Docker Hub 官方仓库能否直连（401 是未认证的正常响应，同样代表可达）
check_dockerhub_direct() {
    local try=1 code
    while [ $try -le 3 ]; do
        code=$(curl -s -o /dev/null -w '%{http_code}' \
            --connect-timeout 8 --max-time 12 \
            "https://registry-1.docker.io/v2/" 2>/dev/null)
        case "$code" in
            200|401) return 0 ;;
        esac
        try=$((try + 1))
    done
    return 1
}

check_proxy_health() {
    local proxy_url="$1"
    # 从 gh_proxy.txt 读回来的 "https://" 是直连标记，不能当前缀拼
    [ "$proxy_url" = "https://" ] && proxy_url=""
    local test_url="${proxy_url}https://raw.githubusercontent.com/octocat/Hello-World/master/README"
    local content="" i

    # 慢网络容错：单次 15s，最多 2 次（国内加速站首包常需 5-10s）
    for i in 1 2; do
        content=$(curl -s --max-time 15 "$test_url" 2>/dev/null)
        if echo "$content" | grep -qi "Hello World"; then
            return 0
        fi
        if echo "$content" | grep -qi '<!DOCTYPE html\|<html'; then
            return 1
        fi
    done

    return 1
}

setup_gh_proxy() {
    local force="${1:-}"
    local cache_dir="${config_dir:-/etc/xiaoya}"
    local cache_file="$cache_dir/gh_proxy.txt"

    # 1) 环境变量手动指定优先
    if [ -n "${gh_proxy}" ]; then
        if [ "$gh_proxy" = "https://" ]; then
            INFO "GitHub 加速站：无需加速（直连模式）"
        else
            INFO "GitHub加速站（手动指定）: ${gh_proxy}"
        fi
        return 0
    fi

    # 2) 实测 GitHub 直连：能直连就完全跳过加速站，不测速、不写缓存绕路
    # GBOX_GH_DIRECT 由启动探测（fuck_docker）传入，1=已确认可用、0=已确认不可用
    # 有结论时直接采信，避免同一轮里再花 45 秒重探一遍
    if [ "${force}" != "--force" ]; then
        case "${GBOX_GH_DIRECT:-}" in
            1)
                gh_proxy="https://"
                mkdir -p "$cache_dir" 2>/dev/null
                echo "$gh_proxy" > "$cache_file" 2>/dev/null
                INFO "GitHub 直连可用，跳过加速站"
                return 0
                ;;
            0)
                WARN "GitHub 直连不可用，准备启用加速站"
                ;;
            *)
                INFO "正在检测 GitHub 直连……"
                if check_github_direct; then
                    gh_proxy="https://"
                    mkdir -p "$cache_dir" 2>/dev/null
                    echo "$gh_proxy" > "$cache_file" 2>/dev/null
                    INFO "GitHub 直连可用，跳过加速站"
                    return 0
                fi
                WARN "GitHub 直连不可用，准备启用加速站"
                ;;
        esac
    fi

    # 3) 命中缓存且仍然可用，直接复用，不再测速
    if [ "${force}" != "--force" ] && [ -s "$cache_file" ]; then
        local cached
        cached=$(head -n1 "$cache_file")
        if [ -n "$cached" ] && check_proxy_health "$cached"; then
            gh_proxy="$cached"
            INFO "GitHub加速站（缓存可用）: ${gh_proxy:-https://（直连）}"
            return 0
        fi
        WARN "缓存的GitHub加速站已失效，重新测速……"
    fi

    local free_proxies=(
        "https://ghfast.top/"
        "https://github.tbedu.top/"
        "https://tvv.tw/"
    )

    local country=""
    local ipv6_address=""
    INFO "正在检测网络环境……"
    country=$(curl -s --max-time 5 ipinfo.io/country 2>/dev/null || echo "")
    ipv6_address=$(curl -s --max-time 3 -6 ipv6.ip.sb 2>/dev/null || echo "")

    local proxy_list=()
    if [ "$country" = "CN" ] || [ -n "$ipv6_address" ] || [ -z "$country" ]; then
        if [ "$country" = "CN" ]; then
            INFO "检测到国内网络，启用GitHub加速"
        elif [ -n "$ipv6_address" ]; then
            INFO "检测到IPv6网络，启用GitHub加速"
        else
            INFO "网络环境检测失败，按国内网络处理，启用GitHub加速"
        fi
        proxy_list+=("${free_proxies[@]}")
        proxy_list+=("https://")
    else
        INFO "非国内网络，GitHub 直连"
        proxy_list+=("https://")
    fi

    INFO "正在测试GitHub加速站可用性……"
    local selected_proxy=""
    for proxy in "${proxy_list[@]}"; do
        if [ "$proxy" = "https://" ]; then
            selected_proxy="$proxy"
            INFO "GitHub 直连"
            break
        fi
        INFO "测试：${proxy}"
        if check_proxy_health "$proxy"; then
            selected_proxy="$proxy"
            INFO "加速站可用：${proxy}"
            break
        fi
        WARN "不可用：${proxy}"
    done

    if [ -z "$selected_proxy" ]; then
        selected_proxy="https://"
        WARN "所有 GitHub 加速站均不可用，本次退回直连（如拉取失败请检查网络或手动指定 gh_proxy）"
    fi
    gh_proxy="$selected_proxy"

    mkdir -p "$cache_dir" 2>/dev/null
    echo "$gh_proxy" > "$cache_file" 2>/dev/null || WARN "加速站配置写入 ${cache_file} 失败（不影响本次运行）"
    INFO "GitHub加速站已确定：${gh_proxy:-https://（直连）}，已记忆到 ${cache_file}"
}

# 统一的 GitHub 下载入口：自动套用当前加速站
gh_curl() {
    local url="$1"; shift
    local proxy="${gh_proxy:-}"
    # gh_proxy 用 "https://" 表示直连，直接拼会得到 https://https://… 的死链（v0.1.10 修）
    [ "$proxy" = "https://" ] && proxy=""
    case "$url" in
        https://github.com/*|https://raw.githubusercontent.com/*|https://objects.githubusercontent.com/*|https://gist.githubusercontent.com/*|https://codeload.github.com/*)
            curl -sSLf --max-time 60 "${proxy}${url}" "$@" ;;
        *)
            curl -sSLf --max-time 60 "$url" "$@" ;;
    esac
}

modify_container_interactive() {
    clear
    echo -e "——————————————————————————————————————— \033[1;33m容器配置修改\033[0m ———————————————————————————————————————"
    echo -e "\n"
    INFO "此功能用于对已存在的Docker容器添加/修改配置参数"
    WARN "注意：修改配置会重建容器，请确保重要数据已备份！"
    echo -e "\n"
    
    # 选择容器
    INFO "获取容器列表..."
    local containers=($(docker ps -a --format '{{.Names}}'))
    
    if [ ${#containers[@]} -eq 0 ]; then
        ERROR "没有找到任何容器！"
        return 1
    fi
    
    echo -e "\033[1;33m可用容器列表：\033[0m"
    for i in "${!containers[@]}"; do
        local status=$(docker inspect -f '{{.State.Status}}' "${containers[$i]}")
        echo -e "[ $((i + 1)) ] ${containers[$i]} [$status]"
    done
    echo -e "[ 0 ] 退出"
    echo -e "\n"
    
    read -erp "请选择要修改的容器序号：" container_select
    
    if [ "$container_select" -eq 0 ]; then
        return 0
    fi
    
    if [ "$container_select" -lt 1 ] || [ "$container_select" -gt ${#containers[@]} ]; then
        ERROR "无效的序号！"
        return 1
    fi
    
    local selected_container="${containers[$((container_select - 1))]}"
    INFO "已选择容器：${selected_container}"
    
    # 使用 runlike 提取配置
    INFO "正在提取容器配置..."
    local runlike_file="${GBOX_TMP}/container_config_${selected_container}_$$.sh"
    
    # runlike 工具就绪（缓存复用）
    if ! ensure_runlike; then
        rm -f "${runlike_file}"
        return 1
    fi

    if ! "${RUNLIKE_BIN}" -p --vid "${selected_container}" > "${runlike_file}"; then
        ERROR "提取容器配置失败！"
        rm -f "${runlike_file}"
        return 1
    fi
    
    INFO "配置已提取到：${runlike_file}"

    # 修复飞牛 OS 等系统上卷名前的容器名前缀（如 "g-box:卷ID" -> "卷ID"）
    sed -i -E 's/(-v[[:space:]]+|--volume[[:space:]]+)"[^:]+:([a-f0-9]{64})"/\1"\2"/g' "$runlike_file"

    # 进入配置修改菜单
    modify_config_menu "$selected_container" "$runlike_file"
    
    rm -f "${runlike_file}"
}

# 配置修改菜单
modify_config_menu() {
    local container_name="$1"
    local config_file="$2"
    
    while true; do
        clear
        echo -e "\033[1;32m—————————————————————————————————— \033[1;31mA I \033[1;33m老 \033[1;36mG \033[1;32m———————————————————————————————————————\033[0m"
        echo -e "\n"
        echo -e "容器名称：\033[1;32m${container_name}\033[0m"
        echo -e "\n"
        echo -e "\033[1;33m1、添加/修改/删除路径挂载\033[0m"
        echo -e "\033[1;33m2、添加/修改/删除环境变量\033[0m"
        echo -e "\033[1;33m3、修改/删除网络模式/端口\033[0m"
        echo -e "\033[1;33m4、添加/删除其他额外参数\033[0m"
        echo -e "\n"
        echo -e "\033[1;32m0、确认所有修改并重建容器\033[0m"
        echo -e "\033[1;31mb、取消修改并返回\033[0m"
        echo -e "\n"
        echo -e "—————————————————————————————————————————————————————————————————————————————————"
        
        read -erp "请选择操作（0-4, b返回）：" menu_choice
        
        case "$menu_choice" in
            1)
                modify_mount "$config_file"
                ;;
            2)
                modify_env "$config_file"
                ;;
            3)
                modify_network "$config_file"
                ;;
            4)
                modify_extra_params "$config_file"
                ;;
            0)
                rebuild_container "$container_name" "$config_file"
                return 0
                ;;
            [Bb])
                INFO "已取消修改"
                # 90 = 用户主动返回，外层 gbx_sub 见到就直接回上级菜单，不再弹「按任意键返回」
                return ${GBOX_CANCEL_SIGNAL:-90}
                ;;
            *)
                ERROR "无效的选择！"
                read -n 1 -rp "按任意键继续"
                ;;
        esac
    done
}

# 1、添加/修改/删除路径挂载
modify_mount() {
    local config_file="$1"
    
    while true; do
        clear
        echo -e "——————————————————————————————————————— \033[1;33m添加/修改/删除挂载\033[0m ———————————————————————————————————————"
        echo -e "\n"
        echo -e "当前挂载列表："
        grep -oE "(--volume|-v)\s+(\"|')?[^[:space:]\"']+(\"|')?:(\"|')?[^[:space:]\"']+(\"|')?(:[a-zA-Z]+)?" "$config_file" | sed 's/^\s*//'
        echo -e "\n"
        echo -e "添加/修改格式：宿主机绝对路径:容器绝对路径"
        echo -e "删除格式：-d 宿主机绝对路径:容器绝对路径"
        echo -e "示例：/home/data:/mnt/data"
        echo -e "示例(删除)：-d /home/data:/mnt/data"
        echo -e "输入 'b' 返回上级菜单"
        echo -e "\n"
        
        read -erp "请输入挂载配置：" mount_input
        
        if [[ $mount_input == [Bb] ]]; then
            break
        fi

        # 删除模式
        if [[ $mount_input == -d* ]]; then
            local del_input=${mount_input#-d }
            del_input=${del_input//\"/}
            del_input=${del_input//\'/}
            
            local del_host_path=$(echo "$del_input" | cut -d':' -f1)
            local del_container_path=$(echo "$del_input" | cut -d':' -f2)
            
            if grep -qE "(--volume|-v)[[:space:]]+(\"|')?${del_host_path}(\"|')?:(\"|')?${del_container_path}(\"|')?" "$config_file"; then
                sed -i -E "\#(--volume|-v)[[:space:]]+(\"|')?${del_host_path}(\"|')?:(\"|')?${del_container_path}(\"|')?(:[a-zA-Z]+)?#d" "$config_file"
                sed -i 's/  */ /g' "$config_file"
                sed -i '/^[[:space:]]*\\*$/d' "$config_file"
                INFO "已删除挂载：${del_input}"
            else
                WARN "未找到匹配的挂载：${del_input}"
            fi
            
            read -n 1 -rp "按任意键继续"
            continue
        fi
        
        # 验证输入格式
        pattern="^[\"']?/[^:\"']+[\"']?:[\"']?/[^:\"']+[\"']?$"
        if [[ ! $mount_input =~ $pattern ]]; then
            ERROR "格式错误！请使用：宿主机绝对路径:容器绝对路径"
            read -n 1 -rp "按任意键继续"
            continue
        fi
        
        local host_path=$(echo "$mount_input" | cut -d':' -f1)
        local container_path=$(echo "$mount_input" | cut -d':' -f2)
        
        if grep -qE "(--volume|-v)[[:space:]]+(\"|')?[^[:space:]\"']+(\"|')?:(\"|')?${container_path}(\"|')?(:[a-zA-Z]+)?([[:space:]]|\\\\|$)" "$config_file"; then
            WARN "容器路径 ${container_path} 已存在挂载，这将修改原有挂载"
            read -erp "是否继续？(y/n)：" confirm
            if [[ ! $confirm == [Yy] ]]; then
                continue
            fi
            sed -i -E "\#(--volume|-v)[[:space:]]+(\"|')?[^[:space:]\"']+(\"|')?:(\"|')?${container_path}(\"|')?(:[a-zA-Z]+)?([[:space:]]|\\\|$)#d" "$config_file"
            sed -i 's/  */ /g' "$config_file"
            sed -i '/^[[:space:]]*\\*$/d' "$config_file"
        fi
        
        # 检查主机路径是否存在
        if [ ! -d "$host_path" ]; then
            WARN "主机目录 ${host_path} 不存在"
            read -erp "是否创建该目录？(y/n)：" create_dir
            if [[ $create_dir == [Yy] ]]; then
                mkdir -p "$host_path"
                INFO "目录已创建：${host_path}"
            else
                WARN "未创建目录，请确保容器运行前目录存在"
            fi
        fi
        
        # 在 --name 之后添加挂载（路径加双引号以支持空格和特殊字符）
        local host_path_escaped="${host_path//\\/\\\\}"
        host_path_escaped="${host_path_escaped//&/\\&}"
        local container_path_escaped="${container_path//\\/\\\\}"
        container_path_escaped="${container_path_escaped//&/\\&}"
        sed -i "s|--name=${container_name} |--name=${container_name} --volume \"${host_path_escaped}\":\"${container_path_escaped}\" |" "$config_file"
        
        INFO "已添加挂载：${host_path} -> ${container_path}"
        read -erp "是否继续添加挂载？(y/n)：" continue_add
        if [[ ! $continue_add == [Yy] ]]; then
            break
        fi
    done
}

modify_env() {
    local config_file="$1"
    
    while true; do
        clear
        echo -e "——————————————————————————————————————— \033[1;33m添加/修改/删除环境变量\033[0m ———————————————————————————————————————"
        echo -e "\n"
        echo -e "当前环境变量列表："
        grep -oE "(--env|-e)[= ][A-Za-z_][A-Za-z0-9_]*=(\"|')?[^[:space:]\"']+(\"|')?" "$config_file" | sed 's/^\s*//'
        echo -e "\n"
        echo -e "添加/修改格式：环境变量名=环境变量值"
        echo -e "删除格式：-d 环境变量名=环境变量值"
        echo -e "示例：TZ=Asia/Shanghai"
        echo -e "示例(删除)：-d TZ=Asia/Shanghai"
        echo -e "输入 'b' 返回上级菜单"
        echo -e "\n"
        
        read -erp "请输入环境变量：" env_input
        
        if [[ $env_input == [Bb] ]]; then
            break
        fi

        if [[ $env_input == -d* ]]; then
            local del_input=${env_input#-d }          
            local del_env_name=$(echo "$del_input" | cut -d'=' -f1)
 
            if grep -qE "(--env|-e)[= ]+${del_env_name}=" "$config_file"; then
                sed -i -E "\#(--env|-e)[= ]+${del_env_name}=[^[:space:]]*#d" "$config_file"
                sed -i 's/  */ /g' "$config_file"
                sed -i '/^[[:space:]]*\\*$/d' "$config_file"
                INFO "已删除环境变量：${del_env_name}"
            else
                WARN "未找到匹配的环境变量：${del_env_name}"
            fi
            
            read -n 1 -rp "按任意键继续"
            continue
        fi
        
        if [[ ! $env_input =~ ^[A-Za-z_][A-Za-z0-9_]*=.+$ ]]; then
            ERROR "格式错误！请使用：环境变量名=环境变量值"
            read -n 1 -rp "按任意键继续"
            continue
        fi
        
        local env_name=$(echo "$env_input" | cut -d'=' -f1)
        local env_value=$(echo "$env_input" | cut -d'=' -f2-)
        
        if grep -qE "(--env|-e)[= ]+${env_name}=" "$config_file"; then
            local current_value=$(grep -oE "(--env|-e)[= ]+${env_name}=[^[:space:]]+" "$config_file" | sed "s/^.*${env_name}=//" | sed 's/\\$//')
            WARN "环境变量 ${env_name} 已存在"
            INFO "当前值：${current_value}"
            INFO "新值：${env_input}"
            read -erp "是否覆盖？(y/n)：" confirm
            if [[ ! $confirm == [Yy] ]]; then
                continue
            fi
            sed -i -E "\#(--env|-e)[= ]+${env_name}=[^[:space:]]*#d" "$config_file"
            sed -i 's/  */ /g' "$config_file"
        fi
        
        sed -i "s|--name=${container_name} |--name=${container_name} --env ${env_input} |" "$config_file"
        
        INFO "已添加环境变量：${env_input}"
        read -erp "是否继续添加环境变量？(y/n)：" continue_add
        if [[ ! $continue_add == [Yy] ]]; then
            break
        fi
    done
}

modify_network() {
    local config_file="$1"
    
    clear
    echo -e "——————————————————————————————————————— \033[1;33m修改/删除网络模式/端口\033[0m ———————————————————————————————————————"
    echo -e "\n"
    
    local current_network="bridge"
    if grep -qE "\s*--network=host\s*" "$config_file" || grep -qE "\s*--net=host\s*" "$config_file"; then
        current_network="host"
    elif grep -qE "\s*--network=|\s*--net=" "$config_file"; then
        current_network=$(grep -oE "\s*--network=[^[:space:]]+|\s*--net=[^[:space:]]+" "$config_file" | head -n1 | cut -d'=' -f2 | sed 's/\\$//')
    fi
    
    INFO "当前网络模式：${current_network}"
    echo -e "\n"
    echo -e "请选择网络模式："
    echo -e "[ 1 ] host 模式"
    echo -e "[ 2 ] bridge 模式"
    echo -e "[ 3 ] 自定义网络"
    echo -e "[ 0 ] 不修改，返回"
    echo -e "\n"
    
    read -erp "请选择：" network_choice
    
    case "$network_choice" in
        1)
            sed -i -E '/--net(work)?=[^[:space:]]*/d' "$config_file"
            sed -i -E '\#(--publish|-p)[= ]+[^[:space:]]+#d' "$config_file"
            sed -i -E '/--ip=[^[:space:]]*/d' "$config_file"
            sed -i 's/  */ /g' "$config_file"
            sed -i "s|--name=${container_name} |--name=${container_name} --network=host |" "$config_file"
            INFO "已设置为 host 网络模式"
            ;;
        2)     
            echo -e "\n"
            INFO "当前端口映射："
            grep -oE "(--publish|-p)[= ]+(\"|')?[0-9]+:[0-9]+(\"|')?[^[:space:]]*" "$config_file" | sed 's/^\s*//'
            echo -e "\n"
            read -erp "是否修改/添加/删除端口映射？(y/n)：" modify_port
            
            if [[ $modify_port == [Yy] ]]; then
                while true; do
                    echo -e "\n"
                    echo -e "添加/修改格式：主机端口:容器端口 或 主机端口:容器端口/tcp 或 主机端口:容器端口/udp"
                    echo -e "删除格式：-d 主机端口:容器端口 或 主机端口:容器端口/tcp 或 主机端口:容器端口/udp"
                    echo -e "示例：8080:80 或 8080:80/tcp"
                    echo -e "示例(删除)：-d 8080:80"
                    echo -e "输入 'b' 完成端口配置"
                    read -erp "请输入端口映射：" port_input
                    
                    if [[ $port_input == [Bb] ]]; then
                        break
                    fi

                    # 删除模式
                    if [[ $port_input == -d* ]]; then
                        local del_input=${port_input#-d }
                        del_input=${del_input//\"/}
                        del_input=${del_input//\'/}
                        
                        local del_host_port=$(echo "$del_input" | cut -d':' -f1)
                        local del_container_port=$(echo "$del_input" | cut -d':' -f2)
                        
                        # 检查是否存在
                        if grep -qE "(--publish|-p)[= ]+(\"|')?${del_host_port}:${del_container_port}(\"|')?" "$config_file"; then
                            sed -i -E "\#(--publish|-p)[= ]+(\"|')?${del_host_port}:${del_container_port}(\"|')?[^[:space:]]*#d" "$config_file"
                            sed -i 's/  */ /g' "$config_file"
                            sed -i '/^[[:space:]]*\\*$/d' "$config_file"
                            INFO "已删除端口映射：${del_input}"
                        else
                            WARN "未找到匹配的端口映射：${del_input}"
                        fi
                        
                        continue
                    fi
                    
                    if [[ ! $port_input =~ ^[0-9]+:[0-9]+(/tcp|/udp)?$ ]]; then
                        ERROR "格式错误！"
                        continue
                    fi
                    
                    local host_port=$(echo "$port_input" | cut -d':' -f1)
                    local container_port=$(echo "$port_input" | cut -d':' -f2)
                    
                    if netstat -tuln 2>/dev/null | grep -q ":${host_port}\s"; then
                        WARN "主机端口 ${host_port} 可能已被占用"
                        read -erp "是否继续？(y/n)：" confirm
                        if [[ ! $confirm == [Yy] ]]; then
                            continue
                        fi
                    fi
                    
                    local container_port_base=$(echo "$container_port" | cut -d'/' -f1)
                    if grep -qE "(--publish|-p)[= ]+(\"|')?[0-9]+:${container_port_base}(\"|')?" "$config_file"; then
                        WARN "容器端口 ${container_port_base} 已存在映射"
                        read -erp "是否覆盖？(y/n)：" confirm
                        if [[ $confirm == [Yy] ]]; then
                            sed -i -E "\#(--publish|-p)[= ]+(\"|')?[0-9]+:${container_port_base}(\"|')?[^[:space:]]*#d" "$config_file"
                            sed -i 's/  */ /g' "$config_file"
                            sed -i '/^[[:space:]]*\\*$/d' "$config_file"
                        else
                            continue
                        fi
                    fi
                    
                    sed -i "s|--name=${container_name} |--name=${container_name} --publish ${port_input} |" "$config_file"
                    INFO "已添加端口映射：${port_input}"
                    
                    read -erp "是否继续添加端口？(y/n)：" continue_port
                    if [[ ! $continue_port == [Yy] ]]; then
                        sed -i -E '/--net(work)?=[^[:space:]]*/d' "$config_file"
                        sed -i -E '/--ip=[^[:space:]]*/d' "$config_file"
                        sed -i 's/  */ /g' "$config_file"
                        break
                    fi
                done
            fi

            INFO "已设置为 bridge 网络模式"
            ;;
        3)
            echo -e "\n"
            INFO "当前网络配置："
            if grep -qE "\s*(--network=|--net=)" "$config_file"; then
                grep -oE "\s*(--network=|--net=)[^[:space:]]+" "$config_file" | sed 's/^\s*//'
            else
                echo "无网络配置，当前为默认bridge模式"
            fi
            echo -e "\n"
            read -erp "请输入自定义网络名称（如：my-network）：" custom_network
            
            if [ -z "$custom_network" ]; then
                ERROR "网络名称不能为空！"
                return 0
            fi

            read -erp "请输入自定义网络IP（如：10.250.0.100），自动分配可直接按回车：" custom_ip

            # 验证用户输入的 IP 是否为合法 IPv4 且属于私有网段（10/8, 172.16/12, 192.168/16）
            validate_private_ip() {
                local ip="$1"
                # 允许空值（表示自动分配）
                if [ -z "$ip" ]; then
                    return 0
                fi

                # 基本格式检查：四段数字，每段 0-255
                if ! printf "%s" "$ip" | grep -Eq '^([0-9]{1,3}\.){3}[0-9]{1,3}$'; then
                    return 1
                fi

                IFS='.' read -r o1 o2 o3 o4 <<EOF
$ip
EOF
                for o in "$o1" "$o2" "$o3" "$o4"; do
                    if [ "$o" -lt 0 ] 2>/dev/null || [ "$o" -gt 255 ] 2>/dev/null; then
                        return 1
                    fi
                done

                # 私有网段检查
                case "$o1" in
                    10)
                        return 0
                        ;;
                    172)
                        if [ "$o2" -ge 16 ] 2>/dev/null && [ "$o2" -le 31 ] 2>/dev/null; then
                            return 0
                        else
                            return 1
                        fi
                        ;;
                    192)
                        if [ "$o2" -eq 168 ] 2>/dev/null; then
                            return 0
                        else
                            return 1
                        fi
                        ;;
                    *)
                        return 1
                        ;;
                esac
            }

            if [ -n "$custom_ip" ]; then
                if ! validate_private_ip "$custom_ip"; then
                    ERROR "输入的 IP 不合法或不属于局域网私有网段，请输入 10.x.x.x、172.16.x.x-172.31.x.x 或 192.168.x.x 的地址，或留空自动分配。"
                    return 0
                fi
            fi

            sed -i -E '/--net(work)?=[^[:space:]]*/d' "$config_file"
            sed -i -E '/--ip=[^[:space:]]*/d' "$config_file"
            sed -i 's/  */ /g' "$config_file"

            if [ -n "$custom_ip" ]; then
                sed -i "s|--name=${container_name} |--name=${container_name} --network=${custom_network} --ip=${custom_ip} |" "$config_file"
                INFO "已设置为自定义网络：${custom_network}，IP：${custom_ip}"
            else
                sed -i "s|--name=${container_name} |--name=${container_name} --network=${custom_network} |" "$config_file"
                INFO "已设置为自定义网络：${custom_network}，IP：自动分配"
            fi

            while true; do
                echo -e "\n"
                echo -e "添加/修改格式：主机端口:容器端口 或 主机端口:容器端口/tcp 或 主机端口:容器端口/udp"
                echo -e "删除格式：-d 主机端口:容器端口 或 主机端口:容器端口/tcp 或 主机端口:容器端口/udp"
                echo -e "示例：8080:80 或 8080:80/tcp"
                echo -e "示例(删除)：-d 8080:80"
                echo -e "输入 'b' 完成端口配置"
                read -erp "请输入端口映射：" port_input
                
                if [[ $port_input == [Bb] ]]; then
                    break
                fi

                # 删除模式
                if [[ $port_input == -d* ]]; then
                    local del_input=${port_input#-d }
                    del_input=${del_input//\"/}
                    del_input=${del_input//\'/}
                    
                    local del_host_port=$(echo "$del_input" | cut -d':' -f1)
                    local del_container_port=$(echo "$del_input" | cut -d':' -f2)
                    
                    # 检查是否存在
                    if grep -qE "(--publish|-p)[= ]+(\"|')?${del_host_port}:${del_container_port}(\"|')?" "$config_file"; then
                        sed -i -E "\#(--publish|-p)[= ]+(\"|')?${del_host_port}:${del_container_port}(\"|')?[^[:space:]]*#d" "$config_file"
                        sed -i 's/  */ /g' "$config_file"
                        sed -i '/^[[:space:]]*\\*$/d' "$config_file"
                        INFO "已删除端口映射：${del_input}"
                    else
                        WARN "未找到匹配的端口映射：${del_input}"
                    fi
                    
                    continue
                fi
                
                if [[ ! $port_input =~ ^[0-9]+:[0-9]+(/tcp|/udp)?$ ]]; then
                    ERROR "格式错误！"
                    continue
                fi
                
                local host_port=$(echo "$port_input" | cut -d':' -f1)
                local container_port=$(echo "$port_input" | cut -d':' -f2)
                
                if netstat -tuln 2>/dev/null | grep -q ":${host_port}\s"; then
                    WARN "主机端口 ${host_port} 可能已被占用"
                    read -erp "是否继续？(y/n)：" confirm
                    if [[ ! $confirm == [Yy] ]]; then
                        continue
                    fi
                fi
                
                local container_port_base=$(echo "$container_port" | cut -d'/' -f1)
                if grep -qE "(--publish|-p)[= ]+(\"|')?[0-9]+:${container_port_base}(\"|')?" "$config_file"; then
                    WARN "容器端口 ${container_port_base} 已存在映射"
                    read -erp "是否覆盖？(y/n)：" confirm
                    if [[ $confirm == [Yy] ]]; then
                        sed -i -E "\#(--publish|-p)[= ]+(\"|')?[0-9]+:${container_port_base}(\"|')?[^[:space:]]*#d" "$config_file"
                        sed -i 's/  */ /g' "$config_file"
                        sed -i '/^[[:space:]]*\\*$/d' "$config_file"
                    else
                        continue
                    fi
                fi
                
                sed -i "s|--name=${container_name} |--name=${container_name} --publish ${port_input} |" "$config_file"
                INFO "已添加端口映射：${port_input}"
                
                read -erp "是否继续添加端口？(y/n)：" continue_port
                if [[ ! $continue_port == [Yy] ]]; then
                    break
                fi
            done
            
            ;;
        0)
            return 0
            ;;
        *)
            ERROR "无效的选择！"
            ;;
    esac
}

modify_extra_params() {
    local config_file="$1"
    
    while true; do
        clear
        echo -e "——————————————————————————————————————— \033[1;33m添加/删除额外参数\033[0m ———————————————————————————————————————"
        echo -e "\n"
        echo -e "请输入完整的Docker参数"
        echo -e "添加格式：参数名=参数值"
        echo -e "删除格式：-d 参数名"
        echo -e "常用设备参数："
        echo -e "  示例：--device=/dev/dri (GPU设备)"
        echo -e "  示例：--gpus=all (所有GPU)"
        echo -e "  示例(删除)：-d --device"
        echo -e "\n"
        echo -e "输入 'b' 返回上级菜单"
        echo -e "\n"
        
        read -erp "请输入参数：" extra_param
        
        if [[ $extra_param == [Bb] ]]; then
            break
        fi
        
        if [ -z "$extra_param" ]; then
            ERROR "参数不能为空！"
            read -n 1 -rp "按任意键继续"
            continue
        fi

        if [[ $extra_param == -d* ]]; then
            local del_input=${extra_param#-d }
            del_input=${del_input//\"/}
            del_input=${del_input//\'/}
            
            if grep -qE -- "${del_input}[= ]" "$config_file"; then
                sed -i -E "\#${del_input}[= ][^[:space:]]*#d" "$config_file"
                
                sed -i 's/  */ /g' "$config_file"
                sed -i '/^[[:space:]]*\\*$/d' "$config_file"
                INFO "已删除参数：${del_input}"
            else
                WARN "未找到匹配的参数：${del_input}"
            fi
            
            read -n 1 -rp "按任意键继续"
            continue
        fi
        
        local param_name=$(echo "$extra_param" | cut -d'=' -f1)
        param_name=$(echo "$param_name" | awk '{print $1}')
        
        if grep -qF "$param_name" "$config_file"; then
            WARN "参数 ${param_name} 可能已存在"
            read -erp "是否继续添加？(y/n)：" confirm
            if [[ ! $confirm == [Yy] ]]; then
                continue
            fi
        fi
        
        if [[ "$extra_param" == --network=host || "$extra_param" == --net=host ]]; then
            if grep -qE "(--publish|-p)[= ]+" "$config_file"; then
                WARN "当前配置包含端口映射(-p)，但添加--network=host后端口映射将无效"
                read -erp "是否继续？(y/n)：" confirm
                if [[ ! $confirm == [Yy] ]]; then
                    continue
                fi
            fi
        elif [[ "$extra_param" == -p* || "$extra_param" == --publish* ]]; then
            if grep -qE "\s*(--network=host|--net=host)\s*" "$config_file"; then
                WARN "当前配置为host网络模式，端口映射可能无法正常工作"
                read -erp "是否继续？(y/n)：" confirm
                if [[ ! $confirm == [Yy] ]]; then
                    continue
                fi
            fi
        fi
        
        sed -i "s|--name=${container_name} |--name=${container_name} ${extra_param} |" "$config_file"
        
        INFO "已添加参数：${extra_param}"
        read -erp "是否继续添加参数？(y/n)：" continue_add
        if [[ ! $continue_add == [Yy] ]]; then
            break
        fi
    done
}

rebuild_container() {
    local container_name="$1"
    local config_file="$2"
    
    clear
    echo -e "——————————————————————————————————————— \033[1;33m确认重建容器\033[0m ———————————————————————————————————————"
    echo -e "\n"
    INFO "容器名称：${container_name}"
    echo -e "\n"
    echo -e "\033[1;33m修改后的配置预览：\033[0m"
    echo -e "\033[0;36m"
    cat "$config_file"
    echo -e "\033[0m"
    echo -e "\n"
    
    echo -e "\033[1;33m配置变更摘要：\033[0m"
    local volume_count=$(grep -oE "(--volume|-v)[= ]+" "$config_file" | wc -l)
    local env_count=$(grep -oE "(--env|-e)[= ]+" "$config_file" | wc -l)
    local port_count=$(grep -oE "(--publish|-p)[= ]+" "$config_file" | wc -l)
    local network=$(grep -oE "(--network|--net)=[^[:space:]]+" "$config_file" | head -n1 | cut -d'=' -f2)
    
    echo -e "  挂载卷数量: $volume_count"
    echo -e "  环境变量数量: $env_count"
    echo -e "  端口映射数量: $port_count"
    echo -e "  网络模式: ${network:-default}"
    echo -e "\n"
    
    WARN "即将重建容器，此操作将："
    echo -e "  1. 停止并删除现有容器"
    echo -e "  2. 使用新配置创建容器"
    echo -e "\n"
    
    read -erp "确认重建容器？(yes/no)：" final_confirm
    
    if [[ ! $final_confirm == "yes" ]]; then
        INFO "已取消重建"
        return 1
    fi
    
    INFO "删除旧容器 ${container_name}..."
    was_running=$(docker inspect -f '{{.State.Running}}' "${container_name}" 2>/dev/null)
    docker rm -f "${container_name}" > /dev/null 2>&1
    
    INFO "创建并启动新容器..."
    if bash "${config_file}"; then
        # 如果是 g-box 容器，生成 diy_mount.txt
        if [[ "$container_name" == "g-box" ]] || [[ "$container_name" =~ g-?box ]]; then
            INFO "检测到 G-Box 容器，正在生成 diy_mount.txt..."

            # 从容器获取 /data 对应的宿主机路径
            local config_dir=$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/data"}}{{.Source}}{{end}}{{end}}' "${container_name}" 2>/dev/null)

            if [ -n "$config_dir" ] && [ -d "$config_dir" ]; then
                local diy_mount_file="${config_dir}/diy_mount.txt"

                # 保留的容器路径（系统挂载，不写入 diy_mount.txt）
                local reserved_dests=("/data" "/www/data" "/var/run/docker.sock")

                # 清空 diy_mount.txt
                > "$diy_mount_file"

                # 使用 docker inspect 获取所有 bind 类型的挂载
                # 使用 bash -c 确保管道正确处理，tr '|' '\n' 将 | 换成换行
                local mounts_output=$(docker inspect -f '{{range .Mounts}}{{if eq .Type "bind"}}{{.Source}}:{{.Destination}}|{{end}}{{end}}' "${container_name}" 2>/dev/null | tr '|' '\n')

                # 确保使用 bash 来处理（避免 zsh 管道问题）
                echo "$mounts_output" | while IFS= read -r mount_info; do
                    [[ -z "$mount_info" ]] && continue

                    # 提取容器路径（第二个字段）
                    local container_path=$(echo "$mount_info" | cut -d':' -f2)

                    # 检查是否是保留路径
                    local is_reserved=false
                    for reserved in "${reserved_dests[@]}"; do
                        if [[ "$container_path" == "$reserved" ]]; then
                            is_reserved=true
                            break
                        fi
                    done

                    # 如果不是保留路径，写入 diy_mount.txt
                    if [ "$is_reserved" = false ]; then
                        # 只取前两个字段（宿主机路径和容器路径），用空格分隔
                        local host_path=$(echo "$mount_info" | cut -d':' -f1)
                        echo "$host_path $container_path" >> "$diy_mount_file"
                    fi
                done

                INFO "已生成 diy_mount.txt: ${diy_mount_file}"
                INFO "内容预览："
                if [ -s "$diy_mount_file" ]; then
                    cat "$diy_mount_file" | while IFS=' ' read -r h c; do
                        [[ -n "$h" && -n "$c" ]] && echo "  - $h:$c"
                    done
                else
                    echo "  （无自定义挂载）"
                fi
            else
                WARN "无法获取容器 /data 目录对应的宿主机路径，跳过生成 diy_mount.txt"
            fi
        fi

        if [ "$was_running" == "true" ]; then
            docker start "${container_name}" > /dev/null 2>&1
            INFO "${container_name} 容器已启动"
        fi
    else
        docker rm -f "${container_name}" > /dev/null 2>&1
        ERROR "容器重构失败，已直接删除，请结合日志排查解决！"
    fi
    
}

export -f INFO ERROR WARN \
    check_path ask_install_path detect_legacy_config_dir check_port check_space check_root check_env check_loop_support check_qnap \
    setup_status command_exists \
    docker_pull update_ailg restore_containers restore_containers_simple \
    xy_media_reunzip \
    ensure_runlike emby_close_6908_port get_docker0_ip wait_emby_start wait_gbox_start \
    cleanup_invalid_loops get_loop_from_state_file update_loop_state_file check_loop_binding smart_bind_loop_device \
    check_proxy_health setup_gh_proxy gh_curl check_github_direct check_dockerhub_direct \
    modify_container_interactive modify_config_menu modify_mount modify_env modify_network modify_extra_params rebuild_container
# EOF:xy_utils.sh
