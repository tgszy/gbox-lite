#!/bin/bash
# shellcheck shell=bash
# shellcheck disable=SC2086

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

# ===== fork patch 001: 可配置基址（改自建源只需改这一行/或设同名环境变量）=====
AILG_BASE="${AILG_BASE:-https://ailg.ggbond.org}"

# ===== fork patch 004: Docker 镜像源单一来源 =====
# v0.1.12 起全脚本只认这一份清单。历史上这里有三份各自漂移的列表：
#   choose_mirrors 里 11 个、REGISTRY_URLS 里 7 个、install.sh 里 10 个，
# 其中一半已经失效，测速白等、写进 daemon.json 还会把 docker pull 全拖死。
# 改这里时记得同步 install.sh 的 DOCKER_MIRRORS。
GBOX_DOCKER_MIRRORS=(
    # 顺序按「失败越快越靠前」排：daemon 和 docker_pull 都是一条条往下试，
    # 慢站排在中间，前面全挂时就要白等十几秒才轮到下一个。
    "docker.1panel.live"     # 200/1609B，直出 OCI index；唯一拉完过 405MB 的
    "docker.adysec.com"      # 200/1609B，但 /v2/ 会超时（所以判据才改成探清单）
    "docker.1ms.run"         # 401，走 token 认证；上游常 toomanyrequests
    "docker.m.daocloud.io"   # 401，走 token 认证
)
# 已移除 docker.imgdb.de：清单探测时好时坏（连测三次 000/15s、000/6s、200/7s），
# 失败的代价是所有源里最大的，收益又不比前两个强，不值得占一个位置（v0.1.20）
# 判活用的 Accept 头：一次声明 docker v2 / OCI index / manifest list 三种类型，
# 免得源按默认类型回 404 被误判（v0.1.20）
GBOX_MIRROR_ACCEPT="application/vnd.docker.distribution.manifest.v2+json,application/vnd.oci.image.index.v1+json,application/vnd.docker.distribution.manifest.list.v2+json"
# =================================================
# =====================================================================
# ===== fork patch 002: 本机/局域网地址一律绕过代理 =====
# 用户常在 SSH 里 export http_proxy/https_proxy 去拉 GitHub，脚本里的 curl 会继承，
# 于是连 192.168.0.111:5678（本机 alist）也被丢给代理，v2raya 直接回
# "503 Service Unavailable + Content-Length: 0"，体积探测因此解析出 0，
# 被误判成"远端文件不存在"。这里把本机与局域网地址加进 no_proxy。
if [ -n "$http_proxy$https_proxy$HTTP_PROXY$HTTPS_PROXY" ]; then
    _lan_ips=$(hostname -I 2>/dev/null | tr ' ' ',')
    export no_proxy="127.0.0.1,localhost,::1,${_lan_ips%,},${no_proxy:-}"
    export NO_PROXY="$no_proxy"
    unset _lan_ips
fi
# =====================================================
# ===== fork patch 003: 三条网络通道职责分离，禁止混用 =====
# 本脚本涉及三类完全不同的加速，作用对象和生效范围各不相同，串用会直接拖死下载：
#
#   ① Docker 镜像拉取 —— 只用 Docker Hub 镜像站
#      对象：ailg/g-box、ailg/ggbond 等镜像
#      实现：docker_pull() 读 <配置目录>/docker_mirrors.txt，
#            拼成 docker pull <镜像站>/<repo:tag>
#      禁止：不要套 GitHub 加速站前缀，也不要加 -x 代理
#
#   ② GitHub 文件下载 —— 只用 GitHub 加速站，其次直连
#      对象：仓库 raw 文件、releases 资产（pg.zip / zx.zip）、脚本自身
#      实现：gh_curl() + gh_proxy（ghfast.top / github.tbedu.top / tvv.tw），
#            gh_proxy="https://" 表示直连（拼接时必须当作空前缀）
#      禁止：不要套 Docker 镜像站前缀
#
#   ③ g-box 容器内 Java 出网 —— 只用局域网代理
#      对象：g-box 里 Java 面板发起的 GitHub 请求（pg/zx 资源包）
#      实现：proxy.txt → JAVA_TOOL_OPTIONS 里的 -Dhttp.proxyHost / -Dhttps.proxyHost
#      原因：Java 不读 HTTP_PROXY / HTTPS_PROXY 环境变量，只认 JVM 系统属性
#
# 另外两处必须"绝对不走代理"的流量：
#   · aria2c 下载 111G Emby 镜像与元数据 —— 目标是本机 alist，已全部带 --no-proxy="*"
#   · 体积探测、端口检测等本机/局域网 curl —— 由 patch 002 的 no_proxy 覆盖
# =====================================================
source "$(dirname "$0")/xy_utils.sh"
source "$(dirname "$0")/xy_sync.sh"

PATH=${PATH}:/bin:/sbin:/usr/bin:/usr/sbin:/usr/local/bin:/usr/local/sbin:~/bin:/opt/homebrew/bin
export PATH

# 非交互环境（TERM 为空/不存在）下 clear 会报 "I need something more specific"，这里静默兜底
clear() { command clear 2>/dev/null || true; }

# ————————————————————————————————————————————————————————————————————————————
# 速装镜像扩容：容量核算
# 上游 exp_ailg 是「累加」语义（再扩 30 就在原基础上 +30G），反复扩容很容易记不清
# 一共扩了多少。这里用同目录的 <img>.gboxsize 记录累计值，并支持直接按"目标总量"
# 输入——脚本内部换算成追加量再交给 exp_ailg，不改变镜像操作本身。
# ————————————————————————————————————————————————————————————————————————————
_expand_meta_file() { printf '%s.gboxsize' "$1"; }

_expand_logged_g() {
    local meta
    meta=$(_expand_meta_file "$1")
    [ -f "$meta" ] || { echo 0; return 0; }
    local v
    v=$(tr -dc '0-9' < "$meta" 2>/dev/null)
    echo "${v:-0}"
}

_expand_save_g() {
    local meta
    meta=$(_expand_meta_file "$1")
    printf '%s\n' "$2" > "$meta" 2>/dev/null || WARN "扩容记录写入 ${meta} 失败（不影响本次扩容）"
}

# 探测远端镜像体积（字节）。
# 上游用 curl --max-time 10 抓 Content-Length，但 115 分享首次取直链实测要 8~14 秒，
# 一旦踩到超时就拿到空值，被后面的判断当成"文件不存在"直接退出。
# 这里把超时放宽到 60 秒并重试，失败时返回非 0 由调用方决定兜底方式。
probe_remote_size() {
    local url="$1" tries="${2:-3}" out="" i
    for i in $(seq 1 "$tries"); do
        out=$(curl -sL --noproxy '*' -D - -o /dev/null --connect-timeout 10 --max-time 60 "$url" 2>/dev/null \
            | grep -i "^Content-Length" | cut -d' ' -f2 | tail -n 1 | tr -d '\r')
        case "$out" in
            ''|*[!0-9]*) out="" ;;
        esac
        if [ -n "$out" ] && [ "$out" -gt 100000 ]; then
            printf '%s' "$out"
            return 0
        fi
        [ "$i" -lt "$tries" ] && sleep 3
    done
    return 1
}

# 展示当前状态并询问扩容量，结果写入全局 expand_size
ask_expand_amount() {
    local img="$1" def="${2:-50}"
    local logged cur_bytes cur_g mode target add

    logged=$(_expand_logged_g "$img")
    cur_bytes=0
    [ -f "$img" ] && cur_bytes=$(stat -c%s "$img" 2>/dev/null || echo 0)
    cur_g=$(( cur_bytes / 1024 / 1024 / 1024 ))

    echo ""
    INFO "镜像文件：${img}"
    [ "$cur_g" -gt 0 ] && INFO "当前文件大小：${cur_g} G"
    if [ "${logged:-0}" -gt 0 ]; then
        INFO "本脚本累计记录已扩容：${Yellow}${logged} G${NC}"
    else
        INFO "当前没有扩容记录，本次输入的数值即扩容总量"
    fi
    echo -e "  \033[1;32m1\033[0m  追加扩容（在当前基础上继续加）"
    echo -e "  \033[1;32m2\033[0m  设为总量（直接输入我要扩到多少 G，含已扩容部分）"
    read -erp "请选择 [1-2，默认 1]：" mode
    mode=${mode:-1}

    if [ "$mode" = "2" ]; then
        while :; do
            read -erp "输入目标扩容总量（单位：GB）：" target
            if ! printf '%s' "$target" | grep -qE '^[0-9]+$' || [ "${target:-0}" -eq 0 ]; then
                WARN "请输入正整数"
                continue
            fi
            if [ "${logged:-0}" -eq 0 ]; then
                WARN "没有扩容记录，无法按总量换算（会把 ${target} G 当作追加量）。"
                read -erp "仍按追加 ${target} G 继续？[y/N]：" _go
                [[ "$_go" == [Yy] ]] || continue
                expand_size="$target"
            else
                add=$(( target - logged ))
                if [ "$add" -le 0 ]; then
                    WARN "当前记录已扩容 ${logged} G，目标 ${target} G 不需要再扩"
                    read -erp "重新输入？[Y/n]：" _again
                    [[ "$_again" == [Nn] ]] && { expand_size=0; return 1; }
                    continue
                fi
                INFO "换算为本次追加：${Green}${add} G${NC}（${logged} → ${target}）"
                expand_size="$add"
            fi
            break
        done
    else
        read -erp "输入本次要追加的大小（单位：GB，默认 ${def}）：" expand_size
        expand_size=${expand_size:-$def}
        if ! printf '%s' "$expand_size" | grep -qE '^[0-9]+$' || [ "${expand_size:-0}" -eq 0 ]; then
            WARN "输入无效，按默认 ${def} G 处理"
            expand_size="$def"
        fi
    fi

    export expand_size
    return 0
}

function get_emby_image() {
    local version=${1:-"4.9.0.38"}
    
    cpu_arch=$(uname -m)
    case $cpu_arch in
    "x86_64" | *"amd64"*)
        emby_image="emby/embyserver:${version}"
        strmhelper_mode="update"
        ;;
    "aarch64" | *"arm64"* | *"armv8"* | *"arm/v8"*)
        emby_image="emby/embyserver_arm64v8:${version}"
        strmhelper_mode="uninstall"
        ;;
    "armv7l")
        emby_image="emby/embyserver_arm32v7:${version}"
        strmhelper_mode="uninstall"
        ;;
    *)
        ERROR "不支持你的CPU架构：$cpu_arch"
        exit 1
        ;;
    esac

    if ! docker images --format '{{.Repository}}:{{.Tag}}' | grep -q ${emby_image}; then
        for i in {1..3}; do
            if docker_pull $emby_image; then
                INFO "${emby_image}镜像拉取成功！"
                break
            fi
        done
    fi

    docker images --format '{{.Repository}}:{{.Tag}}' | grep -q ${emby_image} || { ERROR "${emby_image}镜像拉取失败，请手动安装emby，无需重新运行本脚本，小雅媒体库在${media_dir}！" && exit 1; }
}


function get_config_path() {
    images=("ailg/alist" "xiaoyaliu/alist" "ailg/g-box")
    # 用两个平行数组存容器名和配置目录：
    # 原来 results+=("$name $dir") 再用 awk '{print $2}' 切回来，配置目录含空格时会被截断，
    # 而截断后的值会一路传到 rm -rf 和 docker -v
    local -a res_names=()
    local -a res_dirs=()
    local container_name  # 声明为局部变量
    for image in "${images[@]}"; do
        while IFS= read -r line; do
            container_name=$(printf '%s' "$line" | awk '{print $NF}')
            if command -v jq > /dev/null 2>&1; then
                config_dir=$(docker inspect $container_name | jq -r '.[].Mounts[] | select(.Destination=="/data") | .Source')
            else
                config_dir=$(docker inspect --format '{{range .Mounts}}{{if eq .Destination "/data"}}{{.Source}}{{end}}{{end}}' "$container_name")
            fi
            res_names+=("$container_name")
            res_dirs+=("$config_dir")
        done < <(docker ps -a | grep "$image")
    done
    if [ ${#res_names[@]} -eq 0 ]; then
        # 容器可能已被删除，但宿主机上的数据还在：先找遗留目录，别让用户从零开始
        local _legacy _first
        _legacy=$(detect_legacy_config_dir 2>/dev/null)
        _first=$(printf '%s\n' "$_legacy" | head -n1)
        if [ -n "$_first" ]; then
            INFO "未找到 alist/g-box 容器，但检测到宿主机上已有配置目录："
            printf '%s\n' "$_legacy" | sed 's/^/      /'
            echo ""
            ask_install_path "$_first" "alist/g-box 配置目录"
        else
            ask_install_path "/etc/xiaoya" "alist/g-box 配置目录"
        fi
    elif [ ${#res_names[@]} -eq 1 ]; then
        docker_name="${res_names[0]}"
        config_dir="${res_dirs[0]}"
    else
        for i in "${!res_names[@]}"; do
            printf "[ %-1d ] 容器名: \033[1;33m%-20s\033[0m 配置路径: \033[1;33m%s\033[0m\n" $((i+1)) "${res_names[$i]}" "${res_dirs[$i]}"
        done
        t=15
        while [[ -z "$choice" && $t -gt 0 ]]; do
            printf "\r找到多个alist相关容器，请选择配置目录所在的正确容器（默认选择第一个正在运行的容器）：（%2d 秒后将默认确认）：" $t
            read -r -t 1 -n 1 choice
            [ $? -eq 0 ] && break
            t=$((t - 1))
        done
        choice=${choice:-1}
        docker_name="${res_names[$((choice-1))]}"
        config_dir="${res_dirs[$((choice-1))]}"
    fi
    echo -e "\033[1;37m你选择的alist容器是：\033[1;35m$docker_name\033[0m"
    echo -e "\033[1;37m你选择的配置目录是：\033[1;35m$config_dir\033[0m"
}


get_emby_status() {
    emby_list=()
    emby_order=()

    if command -v mktemp > /dev/null; then
        temp_file=$(mktemp)
    else
        temp_file="${GBOX_TMP}/tmp_img"
    fi
    docker ps -a | grep -E "${search_img}" | awk '{print $1}' > "$temp_file"

    local container_name  # 声明为局部变量
    local image_name      # 声明为局部变量
    while read -r container_id; do
        if docker inspect --format '{{ range .Mounts }}{{ println .Source .Destination }}{{ end }}' $container_id | grep -qE "/xiaoya$ /media|\.img /media\.img"; then
            image_name=$(docker inspect --format '{{.Config.Image}}' "$container_id")
            if [[ "$image_name" == *"emby"* ]]; then
                container_name=$(docker ps -a --format '{{.Names}}' --filter "id=$container_id")
                
                mount_info=$(docker inspect --format '{{ range .Mounts }}{{ println .Source .Destination }}{{ end }}' $container_id)
                
                host_path=$(echo "$mount_info" | grep "\.img /media\.img$" | awk '{print $1}')
                config_img_path=$(echo "$mount_info" | grep "\.img /config\.img$" | awk '{print $1}')
                
                if [ -z "$host_path" ]; then
                    host_path=$(echo "$mount_info" | grep "/xiaoya$ /media$" | awk '{print $1}')
                fi
                
                if [ -n "$config_img_path" ]; then
                    emby_list+=("$container_name:$host_path:$config_img_path")
                else
                    emby_list+=("$container_name:$host_path:")
                fi
                emby_order+=("$container_name")
            fi
        fi
    done < "$temp_file"

    rm "$temp_file"

    if [ ${#emby_list[@]} -ne 0 ]; then
        echo -e "\033[1;37m默认会关闭以下您已安装的小雅emby容器，并删除名为emby的容器！\033[0m"
        for index in "${!emby_order[@]}"; do
            name=${emby_order[$index]}
            for entry in "${emby_list[@]}"; do
                if [[ $entry == $name:* ]]; then
                    container_name=$(echo "$entry" | cut -d':' -f1)
                    host_path=$(echo "$entry" | cut -d':' -f2)
                    config_img_path=$(echo "$entry" | cut -d':' -f3)
                    
                    printf "[ %-1d ] 容器名: \033[1;33m%-20s\033[0m 媒体库路径: \033[1;33m%s\033[0m" $((index + 1)) $name $host_path
                    
                    if [ -n "$config_img_path" ]; then
                        printf " config镜像路径: \033[1;33m%s\033[0m" $config_img_path
                    fi
                    printf "\n"
                fi
            done
        done
    fi
}


function user_emby_fast() {
    download_file_with_aria2c() {
        local file_name="$1"
        local target_dir="$2"
        local file_type="$3"  # "media" 或 "config"
        local remote_size="$4"  # 已获取的远程文件大小
        
        INFO "开始下载${file_type}文件 ${file_name}..."
        
        if [[ -z $remote_size ]] || [[ $remote_size -lt 1 ]]; then
            ERROR "远程文件大小参数无效：$remote_size"
            return 1
        fi
        
        local download_url
        if $use_115_path; then
            download_url="$docker_addr/d/ailg_jf/115/${down_path}/$file_name"
        else
            download_url="$docker_addr/d/ailg_jf/${down_path}/$file_name"
        fi
        
        do_download() {
            docker exec $docker_name ali_clear -1 > /dev/null 2>&1
            docker run --rm --net=host -v "$target_dir:/image" ailg/ggbond:latest \
                aria2c -o /image/$file_name --auto-file-renaming=false --allow-overwrite=true -c -x6 --no-proxy="*" "$download_url"
        }
        
        need_download() {
            [[ ! -f $target_dir/$file_name ]] || \
            [[ -f $target_dir/$file_name.aria2 ]] || \
            [[ $remote_size -gt "$(du -b $target_dir/$file_name 2>/dev/null | cut -f1)" ]]
        }
        
        for attempt in {1..3}; do
            if need_download; then
                if [[ $attempt -eq 1 ]]; then
                    INFO "开始下载${file_type}文件（第${attempt}次）..."
                else
                    WARN "重试下载${file_type}文件（第${attempt}次）..."
                fi
                do_download
            else
                break
            fi
        done

        local final_local_size=$(du -b $target_dir/$file_name 2>/dev/null | cut -f1)
        if [[ -f $target_dir/$file_name.aria2 ]] || [[ $remote_size != "$final_local_size" ]]; then
            ERROR "${file_type}文件下载失败，请检查网络后重新运行脚本！"
            WARN "未下完的${file_type}文件存放在${target_dir}目录，以便您续传下载，如不再需要请手动清除！"
            return 1
        fi
        
        INFO "${file_type}文件下载成功！"
        return 0
    }

    down_config_img() {
        download_file_with_aria2c "$emby_ailg_config" "$image_dir_config" "config" "$remote_config_size"
        return $?
    }

    down_img() {
        if update_ailg ailg/ggbond:latest; then
            INFO "ailg/ggbond:latest 镜像更新成功！"
        else
            ERROR "ailg/ggbond:latest 镜像更新失败，请检查网络后重新运行脚本！"
            exit 1
        fi
        
        if [[ $ok_115 =~ ^[Yy]$ ]]; then
            docker exec $docker_name ali_clear -1 > /dev/null 2>&1
            docker run --rm --net=host -v "$image_dir:/image" ailg/ggbond:latest \
                aria2c -o /image/test.mp4 --auto-file-renaming=false --allow-overwrite=true -c -x6 --no-proxy="*" "$docker_addr/d/ailg_jf/115/gbox_intro.mp4" > /dev/null 2>&1
            test_file_size=$(du -b $image_dir/test.mp4 2>/dev/null | cut -f1)
            if [[ ! -f $image_dir/test.mp4.aria2 ]] && [[ $test_file_size -eq 17675105 ]]; then
                rm -f $image_dir/test.mp4
                use_115_path=true
            else
                use_115_path=false
            fi
        else
            use_115_path=false
        fi
        
        download_file_with_aria2c "$emby_ailg" "$image_dir" "media" "$remote_size"
        if [ $? -ne 0 ]; then
            ERROR "媒体文件下载失败！"
            exit 1
        fi
        
        local_size=$(du -b $image_dir/$emby_ailg | cut -f1)
    }

    check_qnap
    check_loop_support
    while :; do
        clear
        echo -e "———————————————————————————————————— \033[1;33mA  I  老  G\033[0m —————————————————————————————————"
        echo -e "\n"
        echo -e "A、安装小雅EMBY老G速装版会$Red删除原小雅emby容器，如需保留请退出脚本停止原容器进行更名！$NC"
        echo -e "\n"
        echo -e "B、完整版与小雅emby原版一样（含PikPak数据），Lite版无PikPak数据（适合无梯子用户），请按需选择！"
        echo -e "\n"
        echo -e "C、${Yellow}老G速装版会随emby启动自动挂载镜像，感谢DDSRem大佬提供的解决思路！${NC}"
        echo -e "\n"
        echo -e "D、${Red}💡💡💡非固态硬盘且低于8G内存💡💡💡不建议安装4.9版本的Emby!!!${NC}"
        echo -e "\n"
        echo -e "——————————————————————————————————————————————————————————————————————————————————"
        echo -e "\n"
        echo -e "\033[1;32m1、小雅EMBY老G速装 - 115完整版 - 4.9.0.38\033[0m"
        echo -e "\n"
        echo -e "\033[1;35m2、小雅EMBY老G速装 - 115-Lite版 - 4.9.0.38\033[0m"
        echo -e "\n"
        echo -e "——————————————————————————————————————————————————————————————————————————————————"

        read -erp "请输入您的选择（1-2，按b返回上级菜单或按q退出）：" f4_select
        case "$f4_select" in
        1)
            emby_ailg="emby-ailg-115-4.9.mp4"
            emby_img="emby-ailg-115-4.9.img"
            emby_ailg_config="emby-config-4.9.mp4"
            emby_img_config="emby-config-4.9.img"
            space_need=115
            space_need_config=15
            break
            ;;
        2)
            emby_ailg="emby-ailg-lite-115-4.9.mp4"
            emby_img="emby-ailg-lite-115-4.9.img"
            emby_ailg_config="emby-config-lite-4.9.mp4"
            emby_img_config="emby-config-lite-4.9.img"
            space_need=105
            space_need_config=15
            break
            ;;
        [Bb])
            clear
            return $GBOX_CANCEL_SIGNAL
            ;;
        [Qq])
            exit ${GBOX_EXIT_SIGNAL}
            ;;
        *)
            ERROR "输入错误，按任意键重新输入！"
            read -rn 1
            continue
            ;;
        esac
    done

    if [[ $st_gbox =~ "未安装" ]]; then
        ERROR "请先安装G-Box，再执行本安装！"
        return 0
    fi
    umask 000
    [ -z "${config_dir}" ] && get_config_path
    INFO "正在为您清理阿里云盘空间……"
    docker exec $docker_name ali_clear -1 > /dev/null 2>&1
    echo -e "\033[1;35m请输入您的小雅emby媒体库镜像存放路径（请确保大于${space_need}G剩余空间！）:\033[0m"
    read -r image_dir
    echo -e "\033[1;36m—— 媒体库镜像扩容设置 ——\033[0m"
    ask_expand_amount "${image_dir}/${emby_img}" 50 || exit 1
    local expand_size_media=${expand_size}
    echo -e "\033[1;35m请输入您的小雅emby的config镜像存放路径（请确保大于${space_need_config}G剩余空间！与媒体库镜像一致可直接回车！）:\033[0m"
    read -r image_dir_config
    image_dir_config=${image_dir_config:-${image_dir}}
    echo -e "\033[1;36m—— config 镜像扩容设置 ——\033[0m"
    ask_expand_amount "${image_dir_config}/${emby_img_config}" 10 || exit 1
    local expand_size_config=${expand_size}
    expand_size=${expand_size_media}
    # 先询问用户 115 网盘空间是否足够
    read -p "使用115下载镜像请确保cookie正常且网盘剩余空间不低于100G，（按Y/y 确认，按任意键走阿里云盘下载！）: " ok_115
    check_path $image_dir
    check_path $image_dir_config
    if [ -f "${image_dir}/${emby_ailg}" ] || [ -f "${image_dir}/${emby_img}" ]; then
        echo "媒体库镜像文件已存在，跳过空间检查"
    else
        if ! check_space $image_dir $space_need; then
            exit 1
        fi
    fi
    if [ -f "${image_dir_config}/${emby_ailg_config}" ] || [ -f "${image_dir_config}/${emby_img_config}" ]; then
        echo "config镜像文件已存在，跳过空间检查"
    else
        if ! check_space $image_dir_config $space_need_config; then
            exit 1
        fi
    fi

    if [[ "${f4_select}" == [12] ]]; then
        search_img="emby/embyserver|amilys/embyserver"
        del_name="emby"

        down_path="emby"
        get_emby_image 4.9.0.38
        init="run"
        emd_name="xy-emd"
        check_port "emby"
    fi
    get_emby_status

    docker ps -a | grep 'ddsderek/xiaoya-emd' | awk '{print $1}' | xargs -r docker stop
    docker ps -a | grep 'ailg/xy-emd' | awk '{print $1}' | xargs -r docker stop
    if [ ${#emby_list[@]} -ne 0 ]; then
        for entry in "${emby_list[@]}"; do
            op_emby=$(echo "$entry" | cut -d':' -f1)
            host_path=$(echo "$entry" | cut -d':' -f2)
            config_img_path=$(echo "$entry" | cut -d':' -f3)

            docker stop "${op_emby}" &> /dev/null
            INFO "${op_emby}容器已关闭！"

            if [[ "${host_path}" =~ .*\.img ]]; then
                cleanup_invalid_loops "${host_path}"
                
                media_loop=$(losetup -a | grep "${host_path}" | head -n1 | cut -d: -f1)
                if [ -n "$media_loop" ]; then
                    mount | grep "${host_path%/*}/emby-xy" && umount "${host_path%/*}/emby-xy" && losetup -d "$media_loop"
                fi
                
                if [ -n "$config_img_path" ]; then
                    config_loop=$(losetup -a | grep "${config_img_path}" | head -n1 | cut -d: -f1)
                    if [ -n "$config_loop" ]; then
                        mount | grep "${config_img_path%/*}/emby-xy-config" && umount "${config_img_path%/*}/emby-xy-config" && losetup -d "$config_loop"
                    fi
                fi
            else
                mount | grep "${host_path%/*}" && umount "${host_path%/*}"
            fi

            [[ "${op_emby}" == "${del_name}" ]] && docker rm "${op_emby}" && INFO "${op_emby}容器已删除！"
        done
    fi

    emby_name=${del_name}
    mkdir -p "$image_dir/emby-xy" && media_dir="$image_dir/emby-xy"
    mkdir -p "$image_dir_config/emby-xy-config" && config_mount_dir="$image_dir_config/emby-xy-config"

    if [ -s $config_dir/docker_address.txt ]; then
        docker_addr=$(head -n1 $config_dir/docker_address.txt)
    else
        echo "请先配置 $config_dir/docker_address.txt，以便获取docker 地址"
        exit
    fi

    start_time=$(date +%s)
    local media_url config_url local_bytes
    if [[ $ok_115 =~ ^[Yy]$ ]]; then
        media_url="$docker_addr/d/ailg_jf/115/${down_path}/$emby_ailg"
        config_url="$docker_addr/d/ailg_jf/115/${down_path}/$emby_ailg_config"
    else
        media_url="$docker_addr/d/ailg_jf/${down_path}/$emby_ailg"
        config_url="$docker_addr/d/ailg_jf/${down_path}/$emby_ailg_config"
    fi

    remote_size=$(probe_remote_size "$media_url") || remote_size=""
    remote_config_size=$(probe_remote_size "$config_url") || remote_config_size=""
    [ -n "$remote_size" ] && INFO "远端媒体库镜像：${remote_size} 字节"
    [ -n "$remote_config_size" ] && INFO "远端 config 镜像：${remote_config_size} 字节"

    # fork 加固：远端探测失败时，只要本地镜像还在就不阻断流程。
    # 原版这里直接 exit，会让"扩容"在断网/风控一秒钟的情况下彻底卡死。
    if [ -z "$remote_size" ] && [ -f "$image_dir/$emby_img" ]; then
        local_bytes=$(du -b "$image_dir/$emby_img" 2>/dev/null | cut -f1)
        if [ "${local_bytes:-0}" -gt 100000 ]; then
            WARN "远端媒体库镜像大小获取失败，但本地镜像已存在，跳过下载继续"
            remote_size=$local_bytes
        fi
    fi
    if [ -z "$remote_config_size" ] && [ -f "$image_dir_config/$emby_img_config" ]; then
        local_bytes=$(du -b "$image_dir_config/$emby_img_config" 2>/dev/null | cut -f1)
        if [ "${local_bytes:-0}" -gt 100000 ]; then
            WARN "远端 config 镜像大小获取失败，但本地镜像已存在，跳过下载继续"
            remote_config_size=$local_bytes
        fi
    fi

    if [ -z "$remote_size" ] || [ -z "$remote_config_size" ] || [ "$remote_size" -lt 100000 ] || [ "$remote_config_size" -lt 100000 ]; then
        if [ -n "$http_proxy$https_proxy$HTTP_PROXY$HTTPS_PROXY" ]; then
            WARN "当前 shell 存在代理变量：http_proxy=${http_proxy:-} https_proxy=${https_proxy:-}"
            WARN "若代理拦截了本机地址，请先执行 unset http_proxy https_proxy 再重跑脚本"
        fi
        ERROR "获取文件大小失败，请检查网络后重新运行脚本！"
        echo -e "${Yellow}排障步骤：\n1、检查5678打开alist能否正常播放（排除token失效和风控！）"
        echo -e "${Yellow}2、检查alist配置目录的docker_address.txt是否正确指向你的alist访问地址，\n   应为宿主机+5678端口，示例：http://192.168.2.3:5678"
        echo -e "${Yellow}3、检查阿里云盘空间，确保剩余空间大于${space_need}G${NC}"
        echo -e "${Yellow}4、如果打开了阿里快传115，确保有115会员且添加了正确的cookie，不是115会员不要打开阿里快传115！${NC}"
        echo -e "${Yellow}5、💡使用115通道下载失败，检查5678页ailg_jf/115目录的视频是否能放，如cookie正常但此目录提示重新登陆，重启一次G-Box容器即可！💡${NC}"
        echo -e "${Yellow}6、如果网盘空间不足下载文件的2倍大小，在4567页的高级设置中将延时删除设置为2或3秒后重新运行脚本！${NC}"
        exit 1
    fi
    INFO "远程文件大小获取成功！"
    INFO "即将下载${emby_ailg}文件……"
    if [ ! -f $image_dir/$emby_img ]; then
        down_img
    else
        local_size=$(du -b $image_dir/$emby_img | cut -f1)
        [ "$local_size" -lt "$remote_size" ] && down_img
    fi

    INFO "即将下载${emby_ailg_config}配置文件……"
    if [ ! -f $image_dir_config/$emby_img_config ]; then
        down_config_img
        if [ $? -ne 0 ]; then
            ERROR "配置文件下载失败！"
            exit 1
        fi
        local_config_size=$(du -b $image_dir_config/$emby_ailg_config | cut -f1)
    else
        # 外层已确定 $emby_img_config 存在，这里只需再看有没有更精确的 $emby_ailg_config
        if [ -f "$image_dir_config/$emby_ailg_config" ]; then
            local_config_size=$(du -b $image_dir_config/$emby_ailg_config | cut -f1)
        else
            local_config_size=$(du -b $image_dir_config/$emby_img_config | cut -f1)
        fi

        if [ -n "$remote_config_size" ] && [ "$local_config_size" -lt "$remote_config_size" ]; then
            down_config_img
            if [ $? -ne 0 ]; then
                ERROR "配置文件下载失败！"
                exit 1
            fi
        fi
    fi

    mount | grep -qF "$media_dir" && umount "$media_dir"
    if [ "$local_size" -eq "$remote_size" ]; then
        if [ -f "$image_dir/$emby_img" ]; then
            docker run -i --privileged --rm --net=host -v "${image_dir}:/ailg" -v "${media_dir}:/mount_emby" ailg/ggbond:latest \
                bash -c "exp_ailg \"/ailg/${emby_img}\" \"/mount_emby\" ${expand_size} || { echo '执行媒体库镜像扩容失败'; exit 1; }"
            [ $? -eq 0 ] && _expand_save_g "${image_dir}/${emby_img}" "${expand_size:-0}"
        else
            docker run -i --privileged --rm --net=host -v "${image_dir}:/ailg" -v "${media_dir}:/mount_emby" ailg/ggbond:latest \
                bash -c "exp_ailg \"/ailg/${emby_ailg}\" \"/mount_emby\" ${expand_size} || { echo '执行媒体库镜像扩容失败'; exit 1; }"
            [ $? -eq 0 ] && _expand_save_g "${image_dir}/${emby_img}" "${expand_size:-0}"
        fi
    else
        INFO "本地已有镜像，无需重新下载！"
    fi

    mount | grep $config_mount_dir && umount $config_mount_dir
    
    if [ -n "$local_config_size" ] && [ -n "$remote_config_size" ] && [ "$local_config_size" -eq "$remote_config_size" ]; then
        if [ -f "$image_dir_config/$emby_img_config" ]; then
            INFO "开始处理配置文件镜像..."
            docker run -i --privileged --rm --net=host -v "${image_dir_config}:/ailg_config" -v "${config_mount_dir}:/mount_config" ailg/ggbond:latest \
                bash -c "strmhelper \"/ailg_config/${emby_img_config}\" \"/mount_config\" \"${strmhelper_mode}\" && exp_ailg \"/ailg_config/${emby_img_config}\" \"/mount_config\" ${expand_size_config} || { echo '执行strmhelper失败'; exit 1; }"
            [ $? -eq 0 ] && _expand_save_g "${image_dir_config}/${emby_img_config}" "${expand_size_config:-0}"
        elif [ -f "$image_dir_config/$emby_ailg_config" ]; then
            INFO "开始解压配置文件镜像..."
            docker run -i --privileged --rm --net=host -v "${image_dir_config}:/ailg_config" -v "${config_mount_dir}:/mount_config" ailg/ggbond:latest \
                bash -c "strmhelper \"/ailg_config/${emby_ailg_config}\" \"/mount_config\" \"${strmhelper_mode}\" && exp_ailg \"/ailg_config/${emby_img_config}\" \"/mount_config\" ${expand_size_config} || { echo '执行strmhelper失败'; exit 1; }"
            [ $? -eq 0 ] && _expand_save_g "${image_dir_config}/${emby_img_config}" "${expand_size_config:-0}"
        else
            WARN "配置文件镜像不存在，跳过处理"
        fi
    else
        INFO "条件不匹配：local_config_size($local_config_size) != remote_config_size($remote_config_size) 或其中一个为空"
        INFO "本地已有配置文件镜像，无需重新处理！"
    fi

    if [ ! -f /usr/bin/mount_ailg ]; then
        docker cp "${docker_name}":/var/lib/mount_ailg "/usr/bin/mount_ailg"
        chmod 777 /usr/bin/mount_ailg
    fi

    INFO "开始安装小雅emby……"
    host=$(echo $docker_addr | cut -f1,2 -d:)
    if ! [[ -f /etc/nsswitch.conf ]]; then
        echo -e "hosts:\tfiles dns\nnetworks:\tfiles" > /etc/nsswitch.conf
    fi
    #get_emby_image
    if [ -f "$image_dir/${init}" ]; then
        rm -f "$image_dir/${init}"
        docker cp "${docker_name}":/var/lib/${init} "$image_dir/"
        chmod 777 "$image_dir/${init}"
    else
        docker cp "${docker_name}":/var/lib/${init} "$image_dir/"
        chmod 777 "$image_dir/${init}"
    fi
    #if ${del_emby}; then
        # 构建配置镜像挂载参数
        config_mount_params=""
        if [ -f "$image_dir_config/$emby_img_config" ]; then
            config_mount_params="-v $image_dir_config/$emby_img_config:/config.img"
        fi

    if [[ "${emby_image}" =~ emby ]]; then
        ailg_mount_params="-v $image_dir:/ailg"
        if [ -n "$image_dir_config" ] && [ "$image_dir_config" != "$image_dir" ]; then
            ailg_mount_params="$ailg_mount_params -v $image_dir_config:/ailg_config"
        fi
        
        docker run -d --name $emby_name -v /etc/nsswitch.conf:/etc/nsswitch.conf \
            -v "$image_dir/$emby_img:/media.img" \
            $config_mount_params \
            $ailg_mount_params \
            -v "$image_dir/run":/etc/cont-init.d/run \
            --user 0:0 \
            -e UID=0 -e GID=0 -e GIDLIST=0 \
            --net=host \
            --privileged --add-host="xiaoya.host:127.0.0.1" --restart always $emby_image
        echo "http://127.0.0.1:6908" > "$config_dir/emby_server.txt"
        fuck_cors "$emby_name"
    fi


    current_time=$(date +%s)
    elapsed_time=$(awk -v start=$start_time -v end=$current_time 'BEGIN {printf "%.2f\n", (end-start)/60}')
    INFO "${Blue}恭喜您！小雅emby安装完成，安装时间为 ${elapsed_time} 分钟！$NC"
    INFO "小雅emby请登陆${Blue} $host:2345 ${NC}访问，用户名：${Blue} xiaoya ${NC}，密码：${Blue} 1234 ${NC}"
    INFO "注：Emby如果$host:6908可访问，而$host:2345访问失败（502/500等错误），按如下步骤排障：\n\t1、检查$config_dir/emby_server.txt文件中的地址是否正确指向emby的访问地址，即：$host:6908或http://127.0.0.1:6908\n\t2、地址正确重启你的G-Box容器即可。"
    echo -e "\n"
    echo -e "\033[1;33m是否继续安装小雅元数据爬虫同步？${NC}"
    answer=""
    t=30
    while [[ -z "$answer" && $t -gt 0 ]]; do
        printf "\r按Y/y键安装，按N/n退出（%2d 秒后将默认安装）：" $t
        read -r -t 1 -n 1 answer
        t=$((t - 1))
    done

    if [[ ! $answer =~ ^[Nn]$ || -z "$answer" ]]; then
        INFO "正在为您安装小雅元数据爬虫同步……"
        docker rm -f xiaoya-emd &> /dev/null
        docker stop ${emd_name} &> /dev/null
        if [[ $(uname -m) == "armv7l" ]]; then
            emd_image="ailg/xy-emd:arm7-latest"
        else
            emd_image="ailg/xy-emd:latest"
        fi
        
        if update_ailg "${emd_image}"; then
            xy_emby_sync
            if [ $? -eq 0 ]; then
                INFO "小雅元数据同步爬虫安装成功！"
            else
                INFO "小雅元数据同步爬虫安装失败，请重装安装！"
            fi
        else
            ERROR "${emd_image}镜像更新失败，请检查网络后手动安装！" && exit 1
        fi
    else
        INFO "安装完成，您选择不安装小雅爬虫同步！"
    fi
}

fuck_cors() {
    emby_name=${1:-emby}
    local d="/system/dashboard-ui/modules/htmlvideoplayer"
    # 备份用 [ -f ] || cp：重复执行不会把"已打补丁的版本"备份进去，保证备份始终是干净的原件
    docker exec "$emby_name" sh -c "[ -f $d/plugin.js_backup ] || cp $d/plugin.js $d/plugin.js_backup; sed -i 's/&&(elem\.crossOrigin=initialSubtitleStream)//g' $d/plugin.js"
    # 注意：sed 表达式里的双引号必须写成 \"。写成 " 会被外层双引号直接吃掉，
    # 实际传给 sed 的模式会变成 ...IsRemote&&DirectPlay===playMethod?null:anonymous，永远匹配不到（静默 no-op）
    docker exec "$emby_name" sh -c "[ -f $d/basehtmlplayer.js_backup ] || cp $d/basehtmlplayer.js $d/basehtmlplayer.js_backup; sed -i 's/mediaSource\.IsRemote&&\"DirectPlay\"===playMethod?null:\"anonymous\"/null/g' $d/basehtmlplayer.js"
}

general_uninstall() {
    if [ -z "$2" ]; then
        containers=$(docker ps -a --filter "ancestor=${1}" --format "{{.ID}}")
        if [ -n "$containers" ]; then
            INFO "正在卸载${1}镜像的容器..."
            docker rm -f $containers
            INFO "卸载完成。"
        else
            WARN "未安装${1}镜像的容器！"
        fi
    else
        if docker ps -a | grep -qE " ${2}\b"; then
            docker rm -f $2
            INFO "${2}容器卸载完成！"
        else
            WARN "未安装${2}容器！"
        fi
    fi
}

ailg_uninstall() {
    clear
    while true; do
        echo -e "———————————————————————————————————— \033[1;33mA  I  老  G\033[0m —————————————————————————————————"
        echo -e "\n"
        echo -e "\033[1;32m1、卸载老G版alist\033[0m"
        echo -e "\n"
        echo -e "\033[1;35m2、卸载G-Box\033[0m"
        echo -e "\n"
        echo -e "\033[1;32m3、卸载小雅老G速装版EMBY\033[0m"
        echo -e "\n"
        echo -e "\033[1;35m4、卸载小雅EMBY老G速装版爬虫\033[0m"
        echo -e "\n"
        echo -e "——————————————————————————————————————————————————————————————————————————————————"

        read -erp "请输入您的选择（1-4，按b返回上级菜单或按q退出）：" uninstall_select
        case "$uninstall_select" in
        1)
            general_uninstall "ailg/alist:latest"
            general_uninstall "ailg/alist:hostmode"
            break
            ;;
        2)
            general_uninstall "ailg/g-box:hostmode"
            break
            ;;
        3)
            img_uninstall
            break
            ;;
        4)
            general_uninstall "ddsderek/xiaoya-emd:latest" "xiaoya-emd"
            general_uninstall "ailg/xy-emd:latest" "xy-emd"
            break
            ;;
        [Bb])
            clear
            return $GBOX_CANCEL_SIGNAL
            ;;
        [Qq])
            exit ${GBOX_EXIT_SIGNAL}
            ;;
        *)
            ERROR "输入错误，按任意键重新输入！"
            read -rn 1
            continue
            ;;
        esac
    done
    return 0
}

img_uninstall() {   
    INFO "是否${Red}删除老G速装版镜像文件${NC} [Y/n]（保留请按N/n键，按其他任意键默认删除）"
    read -erp "请输入：" clear_img
    [[ ! "${clear_img}" =~ ^[Nn]$ ]] && clear_img="y"

    img_order=()
    search_img="emby/embyserver|amilys/embyserver"
    check_qnap
    get_emby_status > /dev/null
    if [ ${#emby_list[@]} -ne 0 ]; then
        for entry in "${emby_list[@]}"; do
            op_emby=$(echo "$entry" | cut -d':' -f1)
            media_path=$(echo "$entry" | cut -d':' -f2)
            config_img_path=$(echo "$entry" | cut -d':' -f3)

            if docker inspect --format '{{ range .Mounts }}{{ println .Source .Destination }}{{ end }}' "${op_emby}" | grep -qE "\.img /media\.img"; then
                img_order+=("${op_emby}")
            fi
        done

        if [ ${#img_order[@]} -ne 0 ]; then
            echo -e "\033[1;37m请选择你要卸载的老G速装版emby：\033[0m"
            for index in "${!img_order[@]}"; do
                name=${img_order[$index]}
                media_path=""
                config_img_path=""
                for entry in "${emby_list[@]}"; do
                    if [[ $entry == $name:* ]]; then
                        media_path=$(echo "$entry" | cut -d':' -f2)
                        config_img_path=$(echo "$entry" | cut -d':' -f3)
                        break
                    fi
                done
                printf "[ %-1d ] 容器名: \033[1;33m%-20s\033[0m Media: \033[1;33m%s\033[0m Config: \033[1;33m%s\033[0m\n" $((index + 1)) $name $media_path $config_img_path
            done

            while :; do
                read -erp "输入序号：" img_select || { clear; return $GBOX_CANCEL_SIGNAL; }
                # 先校验是纯数字：非数字直接比较会报 integer expression expected，EOF 时还会死循环
                if [[ ! "${img_select}" =~ ^[0-9]+$ ]]; then
                    ERROR "请输入数字序号（1-${#img_order[@]}）"
                    continue
                fi
                if [ "${img_select}" -gt 0 ] && [ "${img_select}" -le ${#img_order[@]} ]; then
                    emby_name=${img_order[$((img_select - 1))]}
                    media_path=""
                    config_img_path=""
                    for entry in "${emby_list[@]}"; do
                        if [[ $entry == $emby_name:* ]]; then
                            media_path=$(echo "$entry" | cut -d':' -f2)
                            config_img_path=$(echo "$entry" | cut -d':' -f3)
                            break
                        fi
                    done

                    media_loop=""
                    config_loop=""
                    
                    if docker exec ${emby_name} test -f /ailg/.loop 2>/dev/null; then
                        media_loop=$(docker exec ${emby_name} grep "^media " /ailg/.loop 2>/dev/null | awk '{print $2}')
                        config_loop=$(docker exec ${emby_name} grep "^config " /ailg/.loop 2>/dev/null | awk '{print $2}')
                    fi

                    if [[ -f "${media_path}" ]]; then
                        disable_auto_mount "${media_path}"
                        INFO "已检查并取消 media 镜像的开机自动挂载配置"
                    fi

                    if [[ -f "${config_img_path}" ]]; then
                        disable_auto_mount "${config_img_path}"
                        INFO "已检查并取消 config 镜像的开机自动挂载配置"
                    fi

                    for op_emby in "${img_order[@]}"; do
                        docker stop "${op_emby}"
                        INFO "${op_emby}容器已关闭！"
                    done

                    docker ps -a | grep 'ddsderek/xiaoya-emd' | awk '{print $1}' | xargs -r docker rm -f
                    docker ps -a | grep 'ailg/xy-emd' | awk '{print $1}' | xargs -r docker rm -f
                    INFO "小雅爬虫容器已删除！"

                    if [ -n "$media_loop" ]; then
                        umount -l "$media_loop" > /dev/null 2>&1
                        losetup -d "$media_loop" > /dev/null 2>&1
                    fi
                    
                    if [ -n "$config_loop" ]; then
                        umount -l "$config_loop" > /dev/null 2>&1
                        losetup -d "$config_loop" > /dev/null 2>&1
                    fi
                    
                    media_mount=${media_path%/*.img}/emby-xy
                    config_mount=${config_img_path%/*.img}/emby-xy-config
                    mount | grep -qF "${media_mount}" && umount "${media_mount}"
                    mount | grep -qF "${config_mount}" && umount "${config_mount}"
                    
                    docker rm ${emby_name}

                    if [[ "${clear_img}" =~ ^[Yy]$ ]]; then
                        if [[ -f "${media_path}" ]]; then
                            rm -f "${media_path}"
                            INFO "已删除媒体库镜像：${Yellow}${media_path}${NC}"
                        fi
                        
                        if [[ -f "${config_img_path}" ]]; then
                            rm -f "${config_img_path}"
                            INFO "已删除config配置镜像：${Yellow}${config_img_path}${NC}"
                        fi
                        
                        INFO "已卸载${Yellow}${emby_name}${NC}容器，并删除所有相关镜像文件！"
                    else
                        INFO "已卸载${Yellow}${emby_name}${NC}容器，未删除镜像文件！"
                        INFO "Media镜像保留在：${Yellow}${media_path}${NC}"
                        INFO "Config镜像保留在：${Yellow}${config_img_path}${NC}"
                    fi
                    break
                else
                    ERROR "您输入的序号无效，请输入一个在 1 到 ${#img_order[@]} 的数字。"
                fi
            done
        else
            INFO "未检测到老G速装版 Emby，返回主菜单"
            return 0
        fi
    else
        INFO "未检测到老G速装版 Emby，返回主菜单"
        return 0
    fi
}

get_img_path() {
    local img_type=${1:-"media"}  # 默认为媒体库镜像，可传入"config"表示配置镜像
    read -erp "请输入您要挂载的镜像的完整路径：（示例：/volume3/emby/emby-ailg-lite-115.img）" img_path    
    img_name=$(basename "${img_path}")
    case "${img_name}" in
    "emby-ailg-115.img" | "emby-ailg-lite-115.img") ;;
    "emby-ailg-115-4.9.img" | "emby-ailg-lite-115-4.9.img") ;;
    "emby-ailg-115.mp4" | "emby-ailg-lite-115.mp4" | "emby-ailg-115-4.9.mp4" | "emby-ailg-lite-115-4.9.mp4")
        img_path="${img_path%.mp4}.img"
        ;;
    "emby-config-4.9.img" | "emby-config-4.9.mp4" | "emby-config-lite-4.9.img" | "emby-config-lite-4.9.mp4" | "emby-config-lite-4.8.0.56.img" | "emby-config-lite-4.8.0.56.mp4");;
    "emby-config-4.8.img" | "emby-config-4.8.mp4" | "emby-config-lite-4.8.img" | "emby-config-lite-4.8.mp4") ;;
    *)
        ERROR "您输入的不是老G的镜像，或已改名，确保文件名正确后重新运行脚本！"
        exit 1
        ;;
    esac
    
    if [[ "$img_type" == "config" ]]; then
        img_mount=${img_path%/*.img}/emby-xy-config
    else
        img_mount=${img_path%/*.img}/emby-xy
    fi
    
    check_path ${img_mount}
}

stop_related_containers() {
    local img_file="$1"
    
    if [[ "$img_file" != *.img ]]; then
        return 0
    fi
    
    INFO "检查与镜像 $img_file 相关的容器..."
    local found_container=false
    
    local container_ids_1=$(docker ps -a --format '{{.ID}}' --filter "ancestor=ailg/xy-emd:latest" 2>/dev/null || echo "")
    local container_ids_2=$(docker ps -a --format '{{.ID}}' --filter "ancestor=ddsderek/xiaoya-emd:latest" 2>/dev/null || echo "")
    local container_ids="$container_ids_1 $container_ids_2"
    
    for container_id in $container_ids; do
        if [ -z "$container_id" ]; then
            continue
        fi
        
        if docker inspect --format '{{ range .Mounts }}{{ println .Source }}{{ end }}' "$container_id" 2>/dev/null | grep -q "$img_file"; then
            local container_name=$(docker ps -a --format '{{.Names}}' --filter "id=$container_id" 2>/dev/null)
            INFO "找到使用镜像 $img_file 的容器: $container_name，正在停止..."
            if docker stop "$container_name" > /dev/null 2>&1; then
                INFO "容器 $container_name 已停止"
                found_container=true
            else
                WARN "停止容器 $container_name 失败，请手动停止容器后重试！"
                exit 1
            fi
        fi
    done
    
    if ! $found_container; then
        INFO "未找到使用镜像 $img_file 的容器"
    fi
    
    return 0
}

smart_mount_img() {
    local img_path="$1"
    local mount_point="$2"
    
    if [ ! -f "$img_path" ]; then
        ERROR "img文件不存在: $img_path"
        return 1
    fi
    
    INFO "开始智能挂载: $img_path -> $mount_point"
    
    mkdir -p "$mount_point"
    
    local loop_device
    if loop_device=$(smart_bind_loop_device "$img_path"); then
        INFO "成功获取loop设备: $loop_device"
        
        if mount "$loop_device" "$mount_point"; then
            INFO "成功挂载: $loop_device -> $mount_point"
            return 0
        else
            ERROR "挂载失败: $loop_device -> $mount_point"
            return 1
        fi
    else
        ERROR "获取loop设备失败: $img_path"
        return 1
    fi
}

mount_img() {
    mount_type=""
    
    if [ -n "$1" ]; then
        mount_type="$1"
    else
        echo -e "\n\033[1;36m=== 镜像挂载类型选择 ===\033[0m"
        echo -e "请选择要挂载的镜像类型："
        echo -e "\033[32m1. media   - 媒体库镜像（默认）\033[0m"
        echo -e "\033[33m2. config  - config配置镜像\033[0m"
        
        while true; do
            read -p "请输入选择 [1-2，默认1]: " type_choice
            type_choice=${type_choice:-1}
            
            case "$type_choice" in
                1|"")
                    mount_type="media"
                    echo -e "\033[32m已选择: 媒体库镜像模式\033[0m"
                    break
                    ;;
                2)
                    mount_type="config"
                    echo -e "\033[33m已选择: 配置镜像模式\033[0m"
                    break
                    ;;
                *)
                    echo -e "\033[31m错误: 请输入1或2\033[0m"
                    ;;
            esac
        done
    fi
    
    img_order=()
    search_img="emby/embyserver|amilys/embyserver"
    check_qnap
    get_emby_status > /dev/null
    INFO "正在获取镜像挂载脚本 mount_ailg（最多等 120 秒）..."
    curl -sSLf --max-time 120 -o /usr/bin/mount_ailg "${AILG_BASE}/mount_ailg"
    if [ ! -f /usr/bin/mount_ailg ]; then
        docker cp g-box:/var/lib/mount_ailg "/usr/bin/mount_ailg"
    fi
    chmod 777 /usr/bin/mount_ailg
    if [ ${#emby_list[@]} -ne 0 ]; then
        for entry in "${emby_list[@]}"; do
            op_emby=$(echo "$entry" | cut -d':' -f1)
            host_path=$(echo "$entry" | cut -d':' -f2)
            config_img_path=$(echo "$entry" | cut -d':' -f3)

            if [[ "$mount_type" == "media" ]]; then
                if docker inspect --format '{{ range .Mounts }}{{ println .Source .Destination }}{{ end }}' "${op_emby}" | grep -qE "\.img /media\.img"; then
                    img_order+=("${op_emby}")
                fi
            elif [[ "$mount_type" == "config" ]]; then
                if docker inspect --format '{{ range .Mounts }}{{ println .Source .Destination }}{{ end }}' "${op_emby}" | grep -qE "\.img /config\.img"; then
                    img_order+=("${op_emby}")
                fi
            fi
        done

        if [ ${#img_order[@]} -ne 0 ]; then
            if [[ "$mount_type" == "media" ]]; then
                echo -e "\033[1;37m请选择你要挂载的媒体库镜像：\033[0m"
            else
                echo -e "\033[1;37m请选择你要挂载的config配置镜像：\033[0m"
            fi
            for index in "${!img_order[@]}"; do
                name=${img_order[$index]}
                display_path=""
                for entry in "${emby_list[@]}"; do
                    if [[ $entry == $name:* ]]; then
                        if [[ "$mount_type" == "media" ]]; then
                            display_path=$(echo "$entry" | cut -d':' -f2)
                            printf "[ %-1d ] 容器名: \033[1;33m%-20s\033[0m 媒体库路径: \033[1;33m%s\033[0m\n" $((index + 1)) $name $display_path
                        else
                            display_path=$(echo "$entry" | cut -d':' -f3)
                            printf "[ %-1d ] 容器名: \033[1;33m%-20s\033[0m 配置路径: \033[1;33m%s\033[0m\n" $((index + 1)) $name $display_path
                        fi
                        break
                    fi
                done
            done
            if [[ "$mount_type" == "media" ]]; then
                printf "[ 0 ] \033[1;33m手动输入需要挂载的媒体库镜像的完整路径\n\033[0m"
            else
                printf "[ 0 ] \033[1;33m手动输入需要挂载的配置镜像的完整路径\n\033[0m"
            fi

            while :; do
                read -erp "输入序号：" img_select || { clear; return $GBOX_CANCEL_SIGNAL; }
                # 先校验是纯数字：非数字直接比较会报 integer expression expected，EOF 时还会死循环
                if [[ ! "${img_select}" =~ ^[0-9]+$ ]]; then
                    ERROR "请输入数字序号（1-${#img_order[@]}）"
                    continue
                fi
                if [ "${img_select}" -gt 0 ] && [ "${img_select}" -le ${#img_order[@]} ]; then
                    emby_name=${img_order[$((img_select - 1))]}
                    img_path=""
                    for entry in "${emby_list[@]}"; do
                        if [[ $entry == $emby_name:* ]]; then
                            if [[ "$mount_type" == "media" ]]; then
                                img_path=$(echo "$entry" | cut -d':' -f2)
                            else
                                img_path=$(echo "$entry" | cut -d':' -f3)
                            fi
                            break
                        fi
                    done
                    
                    if [[ "$mount_type" == "media" ]]; then
                        img_mount=${img_path%/*.img}/emby-xy
                    else
                        img_mount=${img_path%/*.img}/emby-xy-config
                    fi

                    img_loop=""
                    if docker exec ${emby_name} test -f /ailg/.loop 2>/dev/null; then
                        if [[ "$mount_type" == "media" ]]; then
                            img_loop=$(docker exec ${emby_name} grep "^media " /ailg/.loop 2>/dev/null | awk '{print $2}')
                        else
                            img_loop=$(docker exec ${emby_name} grep "^config " /ailg/.loop 2>/dev/null | awk '{print $2}')
                        fi
                    fi

                    # docker stop ${emby_name}
                    # stop_related_containers "${img_path}"

                    cleanup_invalid_loops "${img_path}"
                    
                    # if [ -n "$img_loop" ]; then
                    #     umount -l "$img_loop" > /dev/null 2>&1
                    #     losetup -d "$img_loop" > /dev/null 2>&1
                    # fi
                    host_img_loop=$(losetup -a | grep "${img_path}" | head -n1 | cut -d: -f1)
                    if [ -n "$host_img_loop" ]; then
                        umount -l "$host_img_loop" > /dev/null 2>&1
                        losetup -d "$host_img_loop" > /dev/null 2>&1
                    fi
                    mount | grep -qF "${img_mount}" && umount "${img_mount}"

                    if ! docker ps --format '{{.Names}}' | grep -q "^${emby_name}$"; then
                        if smart_mount_img "${img_path}" "${img_mount}"; then
                            INFO "已将${img_path}挂载到${img_mount}目录！"
                            read -erp "是否将些img镜像设置为开机自动挂载？[y/n] " auto_mount
                            if [[ "$auto_mount" == [yY] ]]; then
                                auto_mount_ailg "${img_path}"
                                INFO "已将${Yellow}${img_path}${NC}设置为开机自动挂载！"
                            fi
                            return 0
                        else
                            ERROR "挂载失败，请重启设备后重试！"
                            return 1
                        fi
                    fi

                    if [ -n "$img_loop" ] && mount "$img_loop" ${img_mount}; then
                        INFO "已将${Yellow}${img_path}${NC}挂载到${Yellow}${img_mount}${NC}目录！" && WARN "如您想操作小雅config数据的同步或更新，请先手动关闭${Yellow}${emby_name}${NC}容器！"
                        read -erp "是否将些img镜像设置为开机自动挂载？[y/n] " auto_mount
                        if [[ "$auto_mount" == [yY] ]]; then
                            auto_mount_ailg "${img_path}"
                            INFO "已将${Yellow}${img_path}${NC}设置为开机自动挂载！"
                        fi
                    else
                        ERROR "挂载失败，${Yellow}${img_mount}${NC}挂载目录非空或已经挂载，请重启设备后重试！" && return 1
                    fi
                    break
                elif [ "${img_select}" -eq 0 ]; then
                    get_img_path "$mount_type"
                    
                    if smart_mount_img "${img_path}" "${img_mount}"; then
                        INFO "已将${img_path}挂载到${img_mount}目录！"
                        read -erp "是否将些img镜像设置为开机自动挂载？[y/n] " auto_mount
                        if [[ "$auto_mount" == [yY] ]]; then
                            auto_mount_ailg "${img_path}"
                            INFO "已将${Yellow}${img_path}${NC}设置为开机自动挂载！"
                        fi
                    else
                        ERROR "挂载失败，请重启设备后重试！"
                        return 1
                    fi
                    break
                else
                    ERROR "您输入的序号无效，请输入一个在 0 到 ${#img_order[@]} 的数字。"
                fi
            done
        else
            echo -e "\033[1;33m未找到挂载img镜像的容器，请手动输入路径：\033[0m"

            get_img_path "$mount_type"
            
            
            if smart_mount_img "${img_path}" "${img_mount}"; then
                INFO "已将${img_path}挂载到${img_mount}目录！"
            else
                ERROR "挂载失败，请重启设备后重试！"
                return 1
            fi
        fi
    else
        echo -e "\033[1;33m未找到挂载img镜像的容器，请手动输入路径：\033[0m"

        get_img_path "$mount_type"
        
        if smart_mount_img "${img_path}" "${img_mount}"; then
            INFO "已将${img_path}挂载到${img_mount}目录！"
        else
            ERROR "挂载失败，请重启设备后重试！"
            return 1
        fi
    fi
}

# 从开机自启文件里只删除"指定 img"的那一行。
# 原来一律用 sed '/mount_ailg/d' 一刀切：挂多个 img 时会把别的镜像的自启项一起删掉，
# 而 /boot/config/go 是 Unraid 的整机启动脚本，删错不可逆。
# 现在按 img 路径精确匹配（双引号、单引号两种写法都算），grep 出错时不动原文件。
drop_mount_line() {   # $1=自启文件  $2=img 路径
    local f="$1" ip="$2" t rc
    [ -f "$f" ] || return 0
    t=$(mktemp "${GBOX_TMP:-/tmp}/drop.XXXXXX" 2>/dev/null) || return 1
    # 只处理本 img 的两种引号写法，顺带把 "sleep 60 && ..." 前缀那种也涵盖
    grep -vF -e "mount_ailg \"${ip}\"" -e "mount_ailg '${ip}'" "$f" > "$t" 2>/dev/null
    rc=$?
    # 0=有匹配已过滤，1=没有本 img 的行（输出即原样，回写无害），2+=出错则放弃
    if [ "$rc" -le 1 ]; then
        cat "$t" > "$f" 2>/dev/null
    else
        rm -f "$t"
        return 1
    fi
    rm -f "$t"
    return 0
}

auto_mount_ailg() {
    local img_path="$1"
    local img_name=$(basename "$img_path" .img)
    local service_name="mount-ailg-${img_name}"

    if [ -f /etc/synoinfo.conf ];then
        OSNAME='synology'
    elif [ -f /etc/unraid-version ];then
        OSNAME='unraid'
    elif command -v systemctl >/dev/null 2>&1 && [ -d /etc/systemd/system ]; then
        OSNAME='systemd'
    elif command -v crontab >/dev/null 2>&1 && ps -ef | grep '[c]ron' >/dev/null 2>&1; then
        OSNAME='other'
    else
        OSNAME='rclocal'
    fi

    COMMAND="/usr/bin/mount_ailg \"${img_path}\""

    if [[ $OSNAME == "synology" ]];then
        if ! grep -qF -- "$COMMAND" /etc/rc.local; then
            cp -f /etc/rc.local /etc/rc.local.bak
            drop_mount_line /etc/rc.local "$img_path"
            if grep -q 'exit 0' /etc/rc.local; then
                sed -i "/exit 0/i\\/usr/bin/mount_ailg \"${img_path}\"" /etc/rc.local
            else
                echo -e "/usr/bin/mount_ailg \"${img_path}\"" >> /etc/rc.local
            fi
            INFO "已在群晖系统的 /etc/rc.local 中配置开机自启"
        else
            INFO "已存在自动挂载配置，跳过添加"
        fi
    elif [[ $OSNAME == "unraid" ]];then
        [ -z "${config_dir}" ] && get_config_path

        if [ -z "${config_dir}" ]; then
            ERROR "无法获取 g-box 配置目录，无法配置开机自动挂载！"
            return 1
        fi

        if [ ! -f "${config_dir}/mount_ailg" ]; then
            local gbox_container=$(docker ps -a | grep 'ailg/g-box' | awk '{print $NF}' | head -n1)
            gbox_container=${gbox_container:-"g-box"}

            if docker ps -a | grep -q "${gbox_container}"; then
                docker cp "${gbox_container}:/var/lib/mount_ailg" "${config_dir}/mount_ailg"
                chmod +x "${config_dir}/mount_ailg"
                INFO "已从 g-box 容器复制 mount_ailg 脚本到配置目录"
            else
                if curl -sSLf --max-time 120 -o "${config_dir}/mount_ailg" "${AILG_BASE}/mount_ailg" 2>/dev/null; then
                    chmod +x "${config_dir}/mount_ailg"
                    INFO "已从远程获取 mount_ailg 脚本到配置目录"
                else
                    ERROR "无法获取 mount_ailg 脚本，配置失败！"
                    return 1
                fi
            fi
        fi

        # Unraid 的 /boot/config/go 是整台机器的启动脚本，改坏了不可逆，所以这里每一步都要能全身而退。
        # 旧写法 `grep -v "mount_ailg" go > tmp; mv tmp go` 有三个坑：
        #   ① grep 失败 / GBOX_TMP 不可写时 mv 会把启动脚本覆盖成 0 字节
        #   ② 宽匹配 "mount_ailg" 会把其它镜像的自启行一起删掉
        #   ③ 写完不校验
        if [ -f /boot/config/go ]; then
            local go_new="${GBOX_TMP}/config.go.new.$$"
            local go_bak="${GBOX_TMP}/config.go.bak.$$"
            local go_rc
            # 只匹配本脚本自己写过的那种行（sleep 60 && .../mount_ailg "…"）
            # 注意 grep -v 的退出码：0=有输出、1=输出为空（全部被过滤）、2+=出错。
            # 空输出在这里是正常结果（原文件只有本脚本那行），不能用 `if ! grep` 判，
            # 否则会把它当成读取失败 —— 那又会变成新的不可达分支
            grep -vE '^sleep 60 && .*/mount_ailg "([^"]*)"' /boot/config/go > "$go_new" 2>/dev/null
            go_rc=$?
            if [ "$go_rc" -gt 1 ]; then
                WARN "读取 /boot/config/go 失败，已跳过清理（原文件未改动）"
                rm -f "$go_new"
            else
                cp -p /boot/config/go "$go_bak" 2>/dev/null && INFO "已备份 /boot/config/go -> ${go_bak}"
                # 用 cat > 原地写：保留原文件的属主与权限（/boot 是 vfat，mv 会换 inode）
                if cat "$go_new" > /boot/config/go 2>/dev/null; then
                    INFO "已清理旧的自动挂载行"
                else
                    WARN "写入 /boot/config/go 失败，尝试从备份恢复"
                    [ -s "$go_bak" ] && cat "$go_bak" > /boot/config/go 2>/dev/null
                fi
                rm -f "$go_new"
            fi
        fi

        if ! echo "sleep 60 && ${config_dir}/mount_ailg \"${img_path}\" > /tmp/mount_ailg.log" >> /boot/config/go 2>/dev/null; then
            ERROR "写入 /boot/config/go 失败，开机自启未生效"
            return 1
        fi

        INFO "已在 Unraid 的 /boot/config/go 中配置开机自启"
    elif [[ $OSNAME == "systemd" ]];then
        local service_file="/etc/systemd/system/${service_name}.service"

        cat > "$service_file" << EOF
[Unit]
Description=Auto mount AILG image: ${img_name}
After=network-online.target docker.service
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/bin/mount_ailg "${img_path}"
RemainAfterExit=yes
StandardOutput=journal
StandardError=journal

[Install]
WantedBy=multi-user.target
EOF

        systemctl daemon-reload
        systemctl enable "${service_name}.service"

        INFO "已创建 systemd 服务: ${service_name}"
        INFO "服务将在开机后自动挂载镜像"
    elif [[ $OSNAME == "other" ]];then
        local wrapper_script="/usr/bin/mount_ailg_wrapper_${img_name}"

        cat > "$wrapper_script" << 'WRAPPEOF'
#!/bin/bash
IMG_PATH="$1"
LOG_FILE="/tmp/mount_ailg_boot.log"

wait_for_ready() {
    local max_wait=120
    local waited=0

    while [ $waited -lt $max_wait ]; do
        if touch /tmp/test_write 2>/dev/null; then
            rm -f /tmp/test_write
            break
        fi
        sleep 2
        waited=$((waited + 2))
    done

    if command -v docker >/dev/null 2>&1; then
        while [ $waited -lt $max_wait ]; do
            if docker info >/dev/null 2>&1; then
                break
            fi
            sleep 2
            waited=$((waited + 2))
        done
    fi

    sleep 5
}

{
    echo "=== $(date '+%Y-%m-%d %H:%M:%S') 开始自动挂载 ==="
    wait_for_ready
    /usr/bin/mount_ailg "$IMG_PATH"
    rc=$?
    # 必须先存 rc：同一行里的 $(date) 是命令替换，执行后 $? 已经被改成 date 的退出码(0)，
    # 写成 echo "=== $(date ...) 退出码: $?" 时日志里永远是 0，挂载失败也看不出来
    echo "=== $(date '+%Y-%m-%d %H:%M:%S') 挂载完成，退出码: $rc ==="
} >> "$LOG_FILE" 2>&1
WRAPPEOF

        chmod +x "$wrapper_script"

        {
            echo "PATH=/usr/sbin:/usr/bin:/sbin:/bin"
            echo "@reboot sleep 30 && $wrapper_script \"${img_path}\""
        } > "${GBOX_TMP}/cronjob.tmp"

        if crontab -l 2>/dev/null | grep -v mount_ailg >> "${GBOX_TMP}/cronjob.tmp"; then
            :
        fi

        crontab ${GBOX_TMP}/cronjob.tmp
        rm -f ${GBOX_TMP}/cronjob.tmp

        INFO "已在 crontab 中配置开机自启"
        INFO "日志将输出到: /tmp/mount_ailg_boot.log"
    else
        if [ ! -f /etc/rc.local ]; then
            echo '#!/bin/bash' > /etc/rc.local
            chmod +x /etc/rc.local
        fi

        if grep -qF -- "$img_path" /etc/rc.local; then
            INFO "已存在自动挂载配置，跳过添加"
        else
            echo -e "\n# 自动挂载 AILG 镜像" >> /etc/rc.local
            echo -e "(sleep 60 && /usr/bin/mount_ailg \"${img_path}\") &" >> /etc/rc.local
            chmod +x /etc/rc.local
            INFO "已在 /etc/rc.local 中配置开机自启"
        fi
    fi
}

disable_auto_mount() {
    local img_path="$1"
    local img_name=$(basename "$img_path" .img)
    local service_name="mount-ailg-${img_name}"

    if [ -f /etc/synoinfo.conf ];then
        OSNAME='synology'
    elif [ -f /etc/unraid-version ];then
        OSNAME='unraid'
    elif command -v systemctl >/dev/null 2>&1 && [ -d /etc/systemd/system ]; then
        OSNAME='systemd'
    elif command -v crontab >/dev/null 2>&1 && ps -ef | grep '[c]ron' >/dev/null 2>&1; then
        OSNAME='other'
    else
        OSNAME='rclocal'
    fi

    COMMAND="/usr/bin/mount_ailg \"${img_path}\""

    if [[ $OSNAME == "synology" ]];then
        if grep -qF -- "$COMMAND" /etc/rc.local 2>/dev/null; then
            cp -f /etc/rc.local /etc/rc.local.bak
            drop_mount_line /etc/rc.local "$img_path"
            INFO "已从群晖系统的 /etc/rc.local 中移除开机自动挂载配置"
        fi
    elif [[ $OSNAME == "unraid" ]];then
        [ -z "${config_dir}" ] && get_config_path

        if grep -qF -- "$COMMAND" /boot/config/go 2>/dev/null; then
            cp -p /boot/config/go "/boot/config/go.bak.$(date +%s)" 2>/dev/null
            drop_mount_line /boot/config/go "$img_path"
            INFO "已从 Unraid 的 /boot/config/go 中移除开机自动挂载配置"
        fi

        if [ -n "${config_dir}" ] && [ -f "${config_dir}/mount_ailg.bak" ]; then
            rm -f "${config_dir}/mount_ailg.bak"
            INFO "已删除 g-box 配置目录中的 mount_ailg 备份文件"
        fi
    elif [[ $OSNAME == "systemd" ]];then
        local service_file="/etc/systemd/system/${service_name}.service"
        if [ -f "$service_file" ]; then
            systemctl stop "${service_name}.service" 2>/dev/null
            systemctl disable "${service_name}.service" 2>/dev/null
            rm -f "$service_file"
            systemctl daemon-reload
            INFO "已移除 systemd 服务: ${service_name}"
        fi
    elif [[ $OSNAME == "other" ]];then
        if crontab -l 2>/dev/null | grep -q "mount_ailg.*${img_path}"; then
            crontab -l 2>/dev/null | grep -v "mount_ailg.*${img_path}" > "${GBOX_TMP}/cronjob.tmp"
            crontab ${GBOX_TMP}/cronjob.tmp 2>/dev/null
            rm -f ${GBOX_TMP}/cronjob.tmp
            INFO "已从 crontab 中移除开机自动挂载配置"
        fi

        local wrapper_script="/usr/bin/mount_ailg_wrapper_${img_name}"
        rm -f "$wrapper_script" 2>/dev/null
    else
        if grep -qF -- "$img_path" /etc/rc.local 2>/dev/null; then
            drop_mount_line /etc/rc.local "$img_path"
            INFO "已从 /etc/rc.local 中移除开机自动挂载配置"
        fi
    fi
}

parse_auto_mount_images() {
    local images=()
    local img_path=""

    if [ -f /etc/synoinfo.conf ];then
        OSNAME='synology'
    elif [ -f /etc/unraid-version ];then
        OSNAME='unraid'
    elif command -v systemctl >/dev/null 2>&1 && [ -d /etc/systemd/system ]; then
        OSNAME='systemd'
    elif command -v crontab >/dev/null 2>&1 && ps -ef | grep '[c]ron' >/dev/null 2>&1; then
        OSNAME='other'
    else
        OSNAME='rclocal'
    fi

    if [[ $OSNAME == "synology" ]] || [[ $OSNAME == "unraid" ]] || [[ $OSNAME == "rclocal" ]]; then
        local config_file=""
        [[ $OSNAME == "synology" || $OSNAME == "rclocal" ]] && config_file="/etc/rc.local"
        [[ $OSNAME == "unraid" ]] && config_file="/boot/config/go"

        if [ -f "$config_file" ]; then
            while IFS= read -r line; do
                if echo "$line" | grep -q "mount_ailg"; then
                    img_path=$(echo "$line" | grep -oP 'mount_ailg\s+"\K[^"]+' || echo "$line" | grep -oP "mount_ailg\s+'\K[^']+")
                    [ -n "$img_path" ] && [ -f "$img_path" ] && images+=("$img_path")
                fi
            done < "$config_file"
        fi
    elif [[ $OSNAME == "systemd" ]];then
        for service_file in /etc/systemd/system/mount-ailg-*.service; do
            if [ -f "$service_file" ]; then
                img_path=$(grep "ExecStart=" "$service_file" | grep -oP 'mount_ailg\s+"\K[^"]+')
                [ -n "$img_path" ] && [ -f "$img_path" ] && images+=("$img_path")
            fi
        done
    elif [[ $OSNAME == "other" ]];then
        if crontab -l 2>/dev/null | grep -q "mount_ailg"; then
            while IFS= read -r line; do
                if echo "$line" | grep -q "mount_ailg"; then
                    img_path=$(echo "$line" | grep -oP 'mount_ailg\s+"\K[^"]+' || echo "$line" | grep -oP "mount_ailg\s+'\K[^']+")
                    [ -n "$img_path" ] && [ -f "$img_path" ] && images+=("$img_path")
                fi
            done < <(crontab -l 2>/dev/null | grep "mount_ailg")
        fi
    fi

    echo "${images[@]}"
}

unmount_image() {
    local img_path="$1"
    local img_name=$(basename "$img_path" .img)
    local img_dir=$(dirname "$img_path")
    local mount_point="${img_dir}/emby-xy"
    local umount_success=0

    INFO "开始卸载镜像: ${img_path}"

    if ! mount | grep -qF "${mount_point}"; then
        WARN "镜像 ${img_name} 未挂载"
        return 0
    fi

    INFO "尝试正常卸载..."
    if umount "${mount_point}" 2>/dev/null; then
        INFO "卸载成功"
        umount_success=1
    else
        WARN "正常卸载失败，尝试强制卸载 (-l)..."
        if umount -l "${mount_point}" 2>/dev/null; then
            INFO "强制卸载成功"
            umount_success=1
        else
            WARN "强制卸载失败，尝试终止占用进程后卸载..."

            local pids=""
            local method=""

            if command -v lsof >/dev/null 2>&1; then
                pids=$(lsof -t "${mount_point}" 2>/dev/null)
                method="lsof"
            elif command -v fuser >/dev/null 2>&1; then
                pids=$(fuser -m "${mount_point}" 2>/dev/null)
                method="fuser"
            elif [ -d /proc ]; then
                for pid in $(ls -1 /proc 2>/dev/null | grep -E '^[0-9]+$'); do
                    if [ -f "/proc/${pid}/mounts" ] && grep -q "${mount_point}" "/proc/${pid}/mounts" 2>/dev/null; then
                        pids="${pids} ${pid}"
                    fi
                done
                method="proc"
            fi

            if [ -n "$pids" ]; then
                INFO "使用 ${method} 找到占用进程: ${pids}"
                kill -9 $pids 2>/dev/null
                sleep 2
                if umount "${mount_point}" 2>/dev/null || umount -l "${mount_point}" 2>/dev/null; then
                    INFO "终止进程后卸载成功"
                    umount_success=1
                else
                    ERROR "终止进程后仍然无法卸载"
                fi
            else
                if [ -z "$method" ]; then
                    WARN "系统中未找到 lsof/fuser 命令，无法查找占用进程"
                    WARN "可以安装 lsof 或 fuser 后重试"
                else
                    WARN "使用 ${method} 未找到占用进程"
                fi
                ERROR "卸载失败，可能需要重启系统"
            fi
        fi
    fi

    return $umount_success
}

manage_auto_mount() {
    while true; do
        clear
        echo -e "———————————————————————————————————— \033[1;33mA  I  老  G\033[0m —————————————————————————————————"
        echo -e "\n"
        echo -e "\033[1;32m1、挂载老G速装版镜像\033[0m"
        echo -e "\033[1;32m2、卸载并取消开机自动挂载\033[0m"
        echo -e "\n"
        echo -e "——————————————————————————————————————————————————————————————————————————————————"

        read -erp "请输入您的选择（1-2，按b返回上级菜单）：" manage_select
        case "$manage_select" in
        1)
            mount_img
            break
            ;;
        2)
            local -a auto_images=()
            # 用 mapfile 读入：$(...) 未加引号会按空格拆开路径，且会吞掉函数返回码
            mapfile -t auto_images < <(parse_auto_mount_images)

            if [ ${#auto_images[@]} -eq 0 ]; then
                WARN "未找到任何开机自动挂载配置"
                break
            fi

            echo -e "\n\033[1;37m找到以下开机自动挂载的镜像：\033[0m"
            for index in "${!auto_images[@]}"; do
                img_path="${auto_images[$index]}"
                img_name=$(basename "$img_path" .img)
                mount_point="${img_path%/*.img}/emby-xy"

                local mount_status=""
                if mount | grep -qF "${mount_point}"; then
                    mount_status="[已挂载]"
                else
                    mount_status="[未挂载]"
                fi

                printf "[ %-1d ] %s %s\n" $((index + 1)) "$img_path" "$mount_status"
            done

            echo -e "\n[ 0 ] \033[1;33m全部卸载\033[0m"
            echo -e "\033[1;31m[ b ] 返回上级菜单\033[0m"

            while :; do
                read -erp "请输入要卸载的镜像序号：" img_select
                # break 2 只是跳出两层 while，函数依旧 return 0，外层还是会弹「按任意键返回」
                if [ "$img_select" = "b" ] || [ "$img_select" = "B" ]; then
                    clear
                    return $GBOX_CANCEL_SIGNAL
                fi

                if [ "$img_select" = "0" ]; then
                    local all_success=1
                    for img_path in "${auto_images[@]}"; do
                        echo -e "\n\033[1;36m========================================\033[0m"
                        unmount_image "$img_path"
                        if [ $? -eq 1 ]; then
                            all_success=0
                        fi
                        disable_auto_mount "$img_path"
                    done

                    echo -e "\n\033[1;36m========================================\033[0m"
                    if [ $all_success -eq 1 ]; then
                        INFO "所有镜像卸载成功，开机自动挂载已取消"
                    else
                        WARN "部分镜像卸载失败"
                        echo -e "\033[1;33m建议重启系统以确保完全释放资源\033[0m"
                    fi
                    break
                elif [ "$img_select" -gt 0 ] && [ "$img_select" -le ${#auto_images[@]} ]; then
                    img_path="${auto_images[$((img_select - 1))]}"
                    echo -e "\n\033[1;36m========================================\033[0m"
                    unmount_image "$img_path"
                    umount_result=$?
                    disable_auto_mount "$img_path"

                    echo -e "\n\033[1;36m========================================\033[0m"

                    if [ $umount_result -eq 1 ]; then
                        WARN "镜像卸载失败或部分失败"
                        echo -e "\033[1;33m建议重启系统以确保完全释放资源\033[0m"
                    else
                        INFO "镜像卸载成功，开机自动挂载已取消"
                    fi

                    read -n 1 -rp "按任意键继续"
                    break
                else
                    ERROR "输入错误，请输入 0-${#auto_images[@]} 或 b 返回"
                fi
            done
            break
            ;;
        [Bb])
            clear
            return $GBOX_CANCEL_SIGNAL
            ;;
        *)
            ERROR "输入错误，按任意键重新输入！"
            read -r -n 1
            continue
            ;;
        esac
    done
}

expand_img() {
    img_order=()
    search_img="emby/embyserver|amilys/embyserver"
    check_qnap
    get_emby_status > /dev/null
    if [ ! -f /usr/bin/mount_ailg ]; then
        docker cp g-box:/var/lib/mount_ailg "/usr/bin/mount_ailg"
        chmod 777 /usr/bin/mount_ailg
    fi
    
    local expand_type=""
    echo -e "\n\033[1;36m=== 镜像扩容类型选择 ===\033[0m"
    echo -e "请选择要扩容的镜像类型："
    echo -e "\033[32m1. media   - 媒体库镜像\033[0m"
    echo -e "\033[33m2. config  - config配置镜像\033[0m"
    
    while true; do
        read -p "请输入选择 [1-2]: " type_choice
        case "$type_choice" in
            1)
                expand_type="media"
                echo -e "\033[32m已选择: 媒体库镜像扩容\033[0m"
                break
                ;;
            2)
                expand_type="config"
                echo -e "\033[33m已选择: 配置镜像扩容\033[0m"
                break
                ;;
            *)
                echo -e "\033[31m错误: 请输入1或2\033[0m"
                ;;
        esac
    done
    
    if [ ${#emby_list[@]} -ne 0 ]; then
        for entry in "${emby_list[@]}"; do
            op_emby=$(echo "$entry" | cut -d':' -f1)
            media_path=$(echo "$entry" | cut -d':' -f2)
            config_img_path=$(echo "$entry" | cut -d':' -f3)
            
            if [[ "$expand_type" == "media" ]]; then
                if [[ "$media_path" == *.img ]] && docker inspect --format '{{ range .Mounts }}{{ println .Source .Destination }}{{ end }}' "${op_emby}" | grep -qE "\.img /media\.img"; then
                    img_order+=("${op_emby}:${media_path}")
                fi
            else
                if [[ -n "$config_img_path" && "$config_img_path" == *.img ]] && docker inspect --format '{{ range .Mounts }}{{ println .Source .Destination }}{{ end }}' "${op_emby}" | grep -qE "\.img /config\.img"; then
                    img_order+=("${op_emby}:${config_img_path}")
                fi
            fi
        done

        if [ ${#img_order[@]} -ne 0 ]; then
            echo -e "\033[1;37m请选择你要扩容的${expand_type}镜像：\033[0m"
            for index in "${!img_order[@]}"; do
                entry=${img_order[$index]}
                name=${entry%%:*}
                img_path=${entry#*:}
                printf "[ %-1d ] 容器名: \033[1;33m%-20s\033[0m 镜像路径: \033[1;33m%s\033[0m\n" $((index + 1)) $name $img_path
            done
            printf "[ 0 ] \033[1;33m手动输入需要扩容的${expand_type}镜像的完整路径\n\033[0m"

            while :; do
                read -erp "输入序号：" img_select || { clear; return $GBOX_CANCEL_SIGNAL; }
                # 先校验是纯数字：非数字直接比较会报 integer expression expected，EOF 时还会死循环
                if [[ ! "${img_select}" =~ ^[0-9]+$ ]]; then
                    ERROR "请输入数字序号（1-${#img_order[@]}）"
                    continue
                fi
                if [ "${img_select}" -gt 0 ] && [ "${img_select}" -le ${#img_order[@]} ]; then
                    selected_entry=${img_order[$((img_select - 1))]}
                    emby_name=${selected_entry%%:*}
                    img_path=${selected_entry#*:}
                    
                    if [[ "$expand_type" == "config" ]]; then
                        img_mount=${img_path%/*.img}/emby-xy-config
                    else
                        img_mount=${img_path%/*.img}/emby-xy
                    fi

                    WARN "注：扩容后镜像文件所在磁盘至少保留3G空间，比如所在磁盘\033[1;33m剩余100G\033[0m空间，扩容数值不能超过\033[1;33m97\033[0m！"
                    ask_expand_amount "$img_path" 50 || { break; }
                    expand_diy_img_path "$expand_type"
                    break
                elif [ "${img_select}" -eq 0 ]; then
                    get_img_path "$expand_type"
                    WARN "注：扩容后镜像文件所在磁盘至少保留3G空间，比如所在磁盘\033[1;33m剩余100G\033[0m空间，扩容数值不能超过\033[1;33m97\033[0m！"
                    ask_expand_amount "$img_path" 50 || { break; }
                    expand_diy_img_path "$expand_type"
                    cleanup_invalid_loops "${img_path}"
                    
                    img_loop=$(losetup -a | grep "${img_path}" | head -n1 | cut -d: -f1)
                    [ -n "$img_loop" ] && losetup -d "$img_loop" > /dev/null 2>&1
                    break
                else
                    ERROR "您输入的序号无效，请输入一个在 0 到 ${#img_order[@]} 的数字。"
                fi
            done
        else
            ERROR "未找到可扩容的${expand_type}镜像，请手动输入路径"
            get_img_path "$expand_type"
            WARN "注：扩容后镜像文件所在磁盘至少保留3G空间，比如所在磁盘\033[1;33m剩余100G\033[0m空间，扩容数值不能超过\033[1;33m97\033[0m！"
            ask_expand_amount "$img_path" 50 || { return; }
            expand_diy_img_path "$expand_type"
            cleanup_invalid_loops "${img_path}"
            
            img_loop=$(losetup -a | grep "${img_path}" | head -n1 | cut -d: -f1)
            [ -n "$img_loop" ] && losetup -d "$img_loop" > /dev/null 2>&1
        fi
    else
        ERROR "未找到任何emby容器，请手动输入镜像路径"
        get_img_path "$expand_type"
        ask_expand_amount "$img_path" 50 || { return; }
        expand_diy_img_path "$expand_type"
        cleanup_invalid_loops "${img_path}"
        
        img_loop=$(losetup -a | grep "${img_path}" | head -n1 | cut -d: -f1)
        [ -n "$img_loop" ] && losetup -d "$img_loop" > /dev/null 2>&1
    fi
}

expand_diy_img_path() { 
    local img_type=${1:-"media"}  # 接收镜像类型参数
    
    image_dir="$(dirname "${img_path}")"
    emby_img="$(basename "${img_path}")"
    
    for op_emby in "${img_order[@]}"; do
        container_name=${op_emby%%:*}
        docker stop "${container_name}"
        INFO "${container_name}容器已关闭！"
    done
    docker ps -a | grep 'ddsderek/xiaoya-emd' | awk '{print $1}' | xargs -r docker stop
    docker ps -a | grep 'ailg/xy-emd' | awk '{print $1}' | xargs -r docker stop
    INFO "小雅爬虫容器已关闭！"

    INFO "清理镜像相关的loop设备: ${img_path}"
    cleanup_invalid_loops "${img_path}"
    img_loop=$(losetup -a | grep "${img_path}" | head -n1 | cut -d: -f1)
    if [ -n "$img_loop" ]; then
        umount -l "$img_loop" > /dev/null 2>&1
        losetup -d "$img_loop" > /dev/null 2>&1
    fi
    mount | grep -qF "${img_mount}" && umount "${img_mount}"
    
    docker run -i --privileged --rm --net=host -v "${image_dir}:/ailg" -v "${img_mount}:/mount_emby" ailg/ggbond:latest \
        exp_ailg "/ailg/$emby_img" "/mount_emby" ${expand_size}
    local _exp_rc=$?

    if [ $_exp_rc -eq 0 ]; then
        local _prev_g _new_g
        _prev_g=$(_expand_logged_g "${img_path}")
        _new_g=$(( ${_prev_g:-0} + ${expand_size:-0} ))
        _expand_save_g "${img_path}" "$_new_g"
        INFO "已记录累计扩容量：${_new_g} G"
    fi

    if [[ "$img_type" == "config" ]]; then
        [ $_exp_rc -eq 0 ] && INFO "配置镜像扩容完成！" || WARN "配置镜像扩容失败，请检查日志！"
    else
        [ $_exp_rc -eq 0 ] && docker start ${emby_name} || WARN "如扩容失败，请重启设备手动关闭emby和小雅爬虫容器后重试！"
    fi
}

user_selecto() {
    while :; do
        clear
        echo -e "———————————————————————————————————— \033[1;33mA  I  老  G\033[0m —————————————————————————————————"
        echo -e "\n"
        echo -e "\033[1;32m1、卸载全在这\033[0m"
        echo -e "\033[1;32m2、挂载/卸载老G速装版镜像\033[0m"
        echo -e "\n"
        echo -e "\033[1;32m3、速装emby镜像扩容\033[0m"
        echo -e "\033[1;32m4、修复docker镜像无法拉取（可手动配置镜像代理）\033[0m"
        echo -e "\033[1;32m5、Emby添加第三方播放器（适用Docker版）\033[0m"
        echo -e "\n"
        echo -e "\033[1;32m6、安装/配置小雅Emby爬虫同步（G-Box专用版）\033[0m"
        echo -e "\033[1;32m7、一键安装小雅Emby音乐资源\033[0m"
        echo -e "\033[1;32m8、img镜像自定义重装小雅EMBY元数据\033[0m"
        echo -e "\n"
        echo -e "\033[1;32m9、屏蔽Emby 6908端口（防止自动跳转）\033[0m"
        echo -e "\n"
        echo -e "\033[1;32m10、容器配置修改（修改挂载点/端口/环境变量）\033[0m"
        echo -e "\033[1;32m11、Emby实例健康巡检与一键修复（过期插件/数据库缓存/日志库）\033[0m"
        echo -e "\n"
        echo -e "\033[1;32m12、Emby 建议优化（缓存/连接/反代/CoverArt 等 7 项，勾选执行）\033[0m"
        echo -e "——————————————————————————————————————————————————————————————————————————————————"
        read -erp "请输入您的选择（1-12，按b返回上级菜单或按q退出）：" fo_select
        case "$fo_select" in
        1) gbx_sub ailg_uninstall ;;
        2) gbx_sub manage_auto_mount ;;
        3) expand_img; break ;;
        4) fix_docker; break ;;
        5) gbx_sub add_player ;;
        6) gbx_sub xy_emby_sync ;;
        7) gbx_sub xy_emby_music ;;
        8) gbx_sub xy_media_reunzip ;;
        9) emby_close_6908_port; break ;;
        10) gbx_sub modify_container_interactive ;;
        11) gbx_sub emby_health_check_and_fix ;;
        12) gbx_sub emby_tune_49 ;;
        [Bb]) clear; return $GBOX_CANCEL_SIGNAL ;;
        [Qq]) exit ${GBOX_EXIT_SIGNAL} ;;
        *)
            ERROR "输入错误，按任意键重新输入！"
            read -r -n 1
            continue
            ;;
        esac
    done
    return 0
}

function xy_emby_music() {
    if [[ $st_gbox =~ "未安装" ]]; then
        ERROR "请先安装G-Box，再执行本安装！"
        return 0
    fi
    umask 000
    [ -z "${config_dir}" ] && get_config_path
    mount_img "media" || exit 1
    if [ -s $config_dir/docker_address.txt ]; then
        docker_address=$(head -n1 $config_dir/docker_address.txt)
        if curl -siL --max-time 20 ${docker_address}/d/README.md | grep -v 302 | grep "x-oss-"; then
            xiaoya_addr=${docker_address}
        else
            ERROR "请检查xiaoya是否正常运行后再试"
            exit 1
        fi
    else
        ERROR "请先配置 $config_dir/docker_address.txt 后重试"
        exit 1
    fi
    
    for i in {1..3}; do
        remote_size=$(curl -sL -D - -o /dev/null --max-time 10 "${xiaoya_addr}/d/元数据/music.mp4" | grep "Content-Length" | cut -d' ' -f2 | tail -n 1 | tr -d '\r')
        [[ -n $remote_size ]] && echo -e "远程music.mp4文件大小：${remote_size}" && break
    done
    
    if [[ -z $remote_size ]]; then
        ERROR "获取远程文件大小失败，请检查网络后重新运行脚本！"
        exit 1
    fi
    
    download_success=false
    for attempt in {1..3}; do
        INFO "第 ${attempt} 次尝试下载music.mp4文件..."
        
        docker run -i \
            --security-opt seccomp=unconfined \
            --rm \
            --net=host \
            -v "${img_mount}:/media" \
            -v "${GBOX_TMP}:/download" \
            --workdir=/download \
            -e LANG=C.UTF-8 \
            ailg/ggbond:latest \
            aria2c -o music.mp4 --continue=true -x6 --no-proxy="*" --conditional-get=true --allow-overwrite=true "${xiaoya_addr}/d/元数据/music.mp4"
        
        local_size=$(du -b ${GBOX_TMP}/music.mp4 | cut -f1)
        
        if [[ -f ${GBOX_TMP}/music.mp4.aria2 ]] || [[ $remote_size -ne "$local_size" ]]; then
            WARN "第 ${attempt} 次下载music.mp4文件不完整，将重新下载！"
            
            if [[ $attempt -eq 3 ]]; then
                ERROR "三次尝试后音乐文件依然下载不完整，请检查网络后重新运行脚本！"
                exit 1
            fi
        else
            INFO "music.mp4文件下载成功，开始解压..."
            download_success=true
            break
        fi
    done
    
    if $download_success; then
        docker run -i \
            --security-opt seccomp=unconfined \
            --rm \
            --net=host \
            -v "${img_mount}:/media" \
            -v "${GBOX_TMP}:/download" \
            --workdir=/download \
            -e LANG=C.UTF-8 \
            ailg/ggbond:latest \
            bash -c "7z x -aoa -bb1 -mmt=16 /download/music.mp4 -o/media/xiaoya/ && chmod -R 777 /media/xiaoya/Music"
        
        if [ $? -eq 0 ]; then
            INFO "${Green}小雅Emby音乐资源安装成功！${NC}"
            INFO "音乐文件已解压到${Blue}${img_mount}/xiaoya/Music${NC}目录"
            INFO "请在Emby中扫描Music目录完成入库，如没有Music媒体库，请自行添加，媒体库命名为Music，类型选音乐，挂载目录为${Blue}/media/Music${NC}"
            
            rm -f ${GBOX_TMP}/music.mp4
        else
            ERROR "音乐资源解压失败，请检查磁盘空间或重新运行脚本！"
        fi
    fi
}


function add_player() {
    while :; do
        clear
        logo
        echo -e "\n"
        echo -e "\033[1;32m请输入您要添加第三方播放器的Docker容器名称！\033[0m"
        WARN "注意：是容器名，不是Docker镜像名！比如：小雅Emby的镜像名是—— emby/embyserver:latest ，容器名是—— emby"
        read -erp "请输入：" container_name
        if [ -z "$container_name" ]; then
            ERROR "未输入容器名称，请重新输入！"
            continue
        fi
        # -x 精确匹配：原来 `docker ps | grep -q emby` 会把 emby2 也认成存在
        if ! docker ps -a --format '{{.Names}}' 2>/dev/null | grep -qx "$container_name"; then
            ERROR "未找到容器，请重新输入！"
            continue
        fi
        if ! docker ps --format '{{.Names}}' 2>/dev/null | grep -qx "$container_name"; then
            WARN "容器 ${container_name} 存在但未运行，请先启动它再添加播放器"
            continue
        fi
        break
    done
        
    WARN "如果您的Emby容器已安装第三方播放器，请勿重复安装；继续请按 y，恢复原样按 r，其他键返回主菜单"
    WARN "如果您用此脚本安装过需要恢复原样，请按 r或R"
    read -erp "请输入：" add_player_choice
    if [[ "$add_player_choice" == [Rr] ]]; then
        restore_player=1
    elif [[ "$add_player_choice" != [Yy] ]]; then
        return 0
    fi
    # find 可能命中多个 index.html（dashboard-ui 与其它页面），多行结果会让后面的
    # docker cp 直接失败。优先取 dashboard-ui 那份，没有再退回第一条
    INDEX_FILE=$(docker exec "$container_name" sh -c "find /system /app /opt -name index.html -path '*dashboard-ui*' 2>/dev/null | head -n1")
    if [ -z "$INDEX_FILE" ]; then
        INDEX_FILE=$(docker exec "$container_name" sh -c "find /system /app /opt -name index.html 2>/dev/null | head -n1")
    fi
    
    if [ -z "$INDEX_FILE" ]; then
        ERROR "未在您的容器中找到index.html路径，操作取消"
        return 1
    fi
    
    INDEX_DIR=$(dirname "$INDEX_FILE")

    if [ "$restore_player" == "1" ]; then
        # 备份文件在容器里，宿主上 [ -f ] 永远为假 —— 原来这里永远走 sed 分支
        if docker exec "$container_name" sh -c "[ -f \"${INDEX_FILE}.bak\" ]" >/dev/null 2>&1; then
            if docker exec "$container_name" sh -c "cp -f \"${INDEX_FILE}.bak\" \"${INDEX_FILE}\"" >/dev/null 2>&1; then
                INFO "恢复成功！已用备份覆盖回原文件"
                return 0
            fi
            ERROR "恢复失败！您可能要重新安装${container_name}容器！"
            return 1
        fi
        if docker exec "$container_name" sh -c "sed -i 's|<script src=\"externalPlayer.js\" defer></script>||g' \"${INDEX_FILE}\"" >/dev/null 2>&1; then
            INFO "恢复成功！未找到备份，已直接移除注入的脚本标签"
            return 0
        fi
        ERROR "恢复失败！您可能要重新安装${container_name}容器！"
        return 1
    fi

    # 幂等：已经注入过就不要再叠一层（原来重复执行会在 </body> 前叠两个 script）
    if docker exec "$container_name" sh -c "grep -q 'externalPlayer.js' \"${INDEX_FILE}\"" >/dev/null 2>&1; then
        INFO "检测到已注入过第三方播放器，跳过本次操作（需要还原请按 r）"
        return 0
    fi

    for i in {1..3}; do
        curl -sSLf --max-time 120 ${AILG_BASE}/externalPlayer.js -o "${GBOX_TMP}/externalPlayer.js"
        if [ -f "${GBOX_TMP}/externalPlayer.js" ]; then
            if grep -q "embyPot" "${GBOX_TMP}/externalPlayer.js"; then
                break
            fi 
        fi
    done
    
    if [ -f "${GBOX_TMP}/externalPlayer.js" ]; then
        if grep -q "embyPot" "${GBOX_TMP}/externalPlayer.js"; then
            docker cp "${GBOX_TMP}/externalPlayer.js" "$container_name":"$INDEX_DIR/externalPlayer.js"
            # 只在第一次生成备份：无条件 cp 会把"已注入"的版本备份进去，
            # 之后再按 r 就恢复不出干净原件了
            docker exec "$container_name" sh -c "[ -f \"${INDEX_FILE}.bak\" ] || cp \"${INDEX_FILE}\" \"${INDEX_FILE}.bak\""
            INFO "备份文件：${INDEX_FILE}.bak"
            docker exec "$container_name" sh -c "sed -i 's|</body>|<script src=\"externalPlayer.js\" defer></script></body>|g' \"$INDEX_FILE\""
            INFO "第三方播放器添加成功！"
        else
            ERROR "文件下载失败，第三方播放器添加失败！"
        fi
    fi
    
    return 0
}

fix_docker() {
    docker_pid() {
        if [ -f /var/run/docker.pid ]; then
            kill -SIGHUP $(cat /var/run/docker.pid)
        elif [ -f /var/run/dockerd.pid ]; then
            kill -SIGHUP $(cat /var/run/dockerd.pid)
        else
            echo "Docker进程不存在，脚本中止执行。"
            if [ "$FILE_CREATED" == false ]; then
                cp $BACKUP_FILE $DOCKER_CONFIG_FILE
                echo -e "\033[1;33m原配置文件：${DOCKER_CONFIG_FILE} 已恢复，请检查是否正确！\033[0m"
            else
                rm -f $DOCKER_CONFIG_FILE
                echo -e "\033[1;31m已删除新建的配置文件：${DOCKER_CONFIG_FILE}\033[0m"
            fi
            return 1
        fi 
    }

    jq_exec() {
        jq --argjson urls "$REGISTRY_URLS_JSON" '
            if has("registry-mirrors") then
                .["registry-mirrors"] = $urls
            else
                . + {"registry-mirrors": $urls}
            end
        ' "$DOCKER_CONFIG_FILE" > "${GBOX_TMP}/dockerd.$$.json" && mv "${GBOX_TMP}/dockerd.$$.json" "$DOCKER_CONFIG_FILE"
    }

    clear
    if ! command_exists "docker"; then
        echo -e $'\033[1;33m你还没有安装docker，请先安装docker，安装后无法拖取镜像再运行脚本！\033[0m'
        echo -e "docker一键安装脚本参考："
        echo -e $'\033[1;32m\tcurl -fsSL https://get.docker.com -o get-docker.sh && sh get-docker.sh\033[0m'
        echo -e "或者："
        echo -e $'\033[1;32m\twget -qO- https://get.docker.com | sh\033[0m'
        exit 1
    fi

    # 与 choose_mirrors 同源，避免"这里写一套、那里写一套"各自漂移。
    # 但候选池里的站是会失效的：原样全量写进 daemon.json，等于让它们接管所有裸
    # docker pull，而 dockerd 的 Go HTTP client 不设读超时，撞上「只建连不回包」的站
    # 会永久挂住（线上实测：fresno.xyz 空回复、dockerhub.anzu.vip 超时，
    # 一次 pull 挂了 7 分 37 秒、read_bytes 全程 0）。所以落盘前先测活。
    echo -e "\033[1;33m正在检测镜像加速站可用性（共 ${#GBOX_DOCKER_MIRRORS[@]} 个）……\033[0m"
    REGISTRY_URLS=()
    local _rm _probe
    for _rm in "${GBOX_DOCKER_MIRRORS[@]}"; do
        # 判据 v0.1.20 换过：原来探 /v2/，但实测有两个能用的源 /v2/ 直接超时
        # （docker.adysec.com、docker.imgdb.de），而 hub.rat.dev 回 302 假活。
        # 改成直接要 hello-world 的清单——这才是拉镜像真正走的那一步。
        _probe=$(curl -s -o /dev/null -w '%{http_code}' \
            -H "Accept: ${GBOX_MIRROR_ACCEPT}" \
            --connect-timeout 4 --max-time 10 \
            "https://${_rm}/v2/library/hello-world/manifests/latest" 2>/dev/null)
        # 200 = 直接给清单；401 = 要 token，docker 客户端自己会走完这套流程；
        # 其余（302 跳网页 / 403 / 404 / 000）都不是能用的 registry
        case "$_probe" in
            200|401)
                REGISTRY_URLS+=("https://${_rm}")
                echo -e "  \033[1;32m✓\033[0m ${_rm}（HTTP ${_probe}）"
                ;;
            *)
                echo -e "  \033[1;31m✗\033[0m ${_rm}（${_probe:-无响应}，已剔除）"
                ;;
        esac
    done

    if [ ${#REGISTRY_URLS[@]} -eq 0 ]; then
        WARN "所有镜像加速站均不可达，本次不写入 registry-mirrors，避免把 docker pull 全拖死"
    fi

    DOCKER_CONFIG_FILE=''
    BACKUP_FILE=''

    REQUIRED_COMMANDS=('awk' 'jq' 'grep' 'cp' 'mv' 'kill')
    for cmd in "${REQUIRED_COMMANDS[@]}"; do
        if ! command_exists "$cmd"; then
            echo "缺少命令: $cmd，尝试安装..."
            if ! install_command "$cmd"; then
                echo "安装 $cmd 失败，请手动安装后再运行脚本。"
                exit 1
            fi
        fi
    done

    read -p $'\033[1;33m是否使用自定义镜像代理？（y/n）: \033[0m' use_custom_registry
    if [[ "$use_custom_registry" == [Yy] ]]; then
        read -p "请输入自定义镜像代理（示例：https://docker.ggbox.us.kg，多个请用空格分开。直接回车将重置为空）: " -a custom_registry_urls
        if [ ${#custom_registry_urls[@]} -eq 0 ]; then
            echo "未输入任何自定义镜像代理，镜像代理将重置为空。"
            REGISTRY_URLS=()
        else
            REGISTRY_URLS=("${custom_registry_urls[@]}")
        fi
    fi

    echo -e "\033[1;33m正在执行修复，请稍候……\033[0m"

    if [ ${#REGISTRY_URLS[@]} -eq 0 ]; then
        REGISTRY_URLS_JSON='[]'
    else
        REGISTRY_URLS_JSON=$(printf '%s\n' "${REGISTRY_URLS[@]}" | jq -R . | jq -s .)
    fi

    if [ -f /etc/synoinfo.conf ]; then
        DOCKER_ROOT_DIR=$(docker info 2>/dev/null | grep 'Docker Root Dir' | awk -F': ' '{print $2}')
        DOCKER_CONFIG_FILE="${DOCKER_ROOT_DIR%/@docker}/@appconf/ContainerManager/dockerd.json"
    elif command_exists busybox; then
        DOCKER_CONFIG_FILE=$(ps | grep dockerd | awk '{for(i=1;i<=NF;i++) if ($i ~ /^--config-file(=|$)/) {if ($i ~ /^--config-file=/) print substr($i, index($i, "=") + 1); else print $(i+1)}}')
    else
        DOCKER_CONFIG_FILE=$(ps -ef | grep dockerd | awk '{for(i=1;i<=NF;i++) if ($i ~ /^--config-file(=|$)/) {if ($i ~ /^--config-file=/) print substr($i, index($i, "=") + 1); else print $(i+1)}}')
    fi

    DOCKER_CONFIG_FILE=${DOCKER_CONFIG_FILE:-/etc/docker/daemon.json}

    if [ ! -f "$DOCKER_CONFIG_FILE" ]; then
        echo "配置文件 $DOCKER_CONFIG_FILE 不存在，创建新文件。"
        mkdir -p "$(dirname "$DOCKER_CONFIG_FILE")" && echo "{}" > "$DOCKER_CONFIG_FILE"
        FILE_CREATED=true
    else
        FILE_CREATED=false
    fi

    if [ "$FILE_CREATED" == false ]; then
        BACKUP_FILE="${DOCKER_CONFIG_FILE}.bak"
        cp -f $DOCKER_CONFIG_FILE $BACKUP_FILE
    fi

    jq_exec

    if ! docker_pid; then
        exit 1
    fi

    if [ "$REGISTRY_URLS_JSON" == '[]' ]; then
        echo -e "\033[1;33m已清空镜像代理，不再检测docker连接性，直接退出！\033[0m"
        exit 0
    fi

    docker rmi hello-world:latest >/dev/null 2>&1
    # 这个裸 pull 也必须封顶：dockerd 没有读超时，坏 mirror 会让它永久挂住，
    # 下面这套「失败就回滚配置」的保护会先把自己卡死，根本轮不到回滚
    _hw_ok=0
    if command -v timeout > /dev/null 2>&1; then
        timeout 120 docker pull hello-world && _hw_ok=1
    else
        docker pull hello-world && _hw_ok=1
    fi
    if [ "$_hw_ok" -eq 1 ]; then
        echo -e "\033[1;32mNice！Docker下载测试成功，配置更新完成！\033[0m"
    else
        echo -e "\033[1;31m哎哟！Docker测试下载失败，恢复原配置文件...\033[0m"
        if [ "$FILE_CREATED" == false ]; then
            cp -f $BACKUP_FILE $DOCKER_CONFIG_FILE
            echo -e "\033[1;33m原配置文件：${DOCKER_CONFIG_FILE} 已恢复，请检查是否正确！\033[0m"
            docker_pid
        else
            REGISTRY_URLS_JSON='[]'
            jq_exec
            docker_pid
            rm -f $DOCKER_CONFIG_FILE
            echo -e "\033[1;31m已删除新建的配置文件：${DOCKER_CONFIG_FILE}\033[0m"
        fi  
    fi
}

extract_container_version() {
    local container_name="$1"
    local version_file="${GBOX_TMP}/GB_version_${container_name}"
    
    if docker cp "${container_name}:/opt/atv/data/GB_version" "$version_file" 2>/dev/null; then
        if [ -f "$version_file" ] && [ -s "$version_file" ]; then
            local version_content=$(cat "$version_file")
            rm -f "$version_file"
            
            if [[ "$version_content" =~ ^GB\.([0-9]{6})\.[0-9]{4}$ ]]; then
                echo "${BASH_REMATCH[1]}"
                return 0
            fi
        fi
    fi
    return 1
}

# 版本检查和数据库备份函数
check_version_and_backup() {
    local version_to_check="$1"
    local container_name="$2"
    
    if [ -n "$container_name" ]; then
        local container_version=$(extract_container_version "$container_name")
        if [ -n "$container_version" ]; then
            version_to_check="$container_version"
            INFO "从容器 $container_name 中提取到版本号: $version_to_check"
        fi
    fi
    
    if [ -n "$version_to_check" ] && [ "$version_to_check" -lt 251018 ]; then
        echo -e "${Yellow}检测到G-Box版本 ${version_to_check} 低于 251018${NC}"
        echo -e "${Yellow}由于架构更新，251018以前的版本需要删除数据库升级安装${NC}"
        echo -e "${Red}继续升级会删除现有的数据库文件，如需备份请中止安装完成备份后再重新运行脚本：${NC}"
        echo -e "${Cyan}1. 去4567页面备份cookie/token/自定义资源等（安装将终止）${NC}"
        echo -e "${Cyan}2. 继续安装（当前数据库atv.mv.db/atv.trace.db将自动备份后删除）${NC}"
        read -erp "$(WARN "请选择操作（1/2）：")" backup_choice
        
        if [ "$backup_choice" = "1" ]; then
            INFO "备份参考https://www.bilibili.com/video/BV1U2WszhEih/，安装已终止。"
            exit 0
        else
            INFO "继续安装，将自动备份数据库文件，安装完成后请删除config/data目录下atv.mv.db/atv.trace.db文件！"
            if [ -f "${config_dir}/atv.mv.db" ]; then
                mv "${config_dir}/atv.mv.db" "${config_dir}/atv.mv.db.bak"
                INFO "已备份 atv.mv.db 为 atv.mv.db.bak"
            fi
            if [ -f "${config_dir}/atv.trace.db" ]; then
                mv "${config_dir}/atv.trace.db" "${config_dir}/atv.trace.db.bak"
                INFO "已备份 atv.trace.db 为 atv.trace.db.bak"
            fi
        fi
    fi
}

function user_gbox() {
    WARN "安装g-box会卸载已安装的G-Box和小雅tv-box以避免端口冲突！"
    read -erp "请选择：（确认按Y/y，否则按任意键返回！）" re_setup
    _update_img="ailg/g-box:hostmode"
    if [[ $re_setup == [Yy] ]]; then
        image_keywords=("ailg/alist" "xiaoyaliu/alist" "ailg/g-box" "haroldli/xiaoya-tvbox")
        for keyword in "${image_keywords[@]}"; do
            for container_id in $(docker ps -a | grep "$keyword" | awk '{print $1}'); do
                config_dir=$(docker inspect "$container_id" | jq -r '.[].Mounts[] | select(.Destination=="/data") | .Source')
                
                if [[ "$keyword" == "ailg/g-box" ]]; then
                    container_name=$(docker inspect "$container_id" --format '{{.Name}}' | sed 's/^\///')
                    check_version_and_backup "" "$container_name"
                fi
                
                if docker rm -f "$container_id"; then
                    echo -e "${container_id}容器已删除！"
                fi
            done
        done

        if ! update_ailg "${_update_img}"; then
            ERROR "G-Box镜像拉取失败，请检查网络环境或稍后再试！"
            exit 1
        fi
    else
        return 0
    fi
    check_port "g-box"
    
    if [[ -n "$config_dir" ]]; then
        INFO "你原来G-Box/小雅alist/tvbox的配置路径是：${Blue}${config_dir}${NC}，可使用原有配置继续安装！"
        read -erp "确认请按任意键，或者按N/n手动输入路径：" user_select_0
        if [[ $user_select_0 == [Nn] ]]; then
            ask_install_path "/etc/g-box" "G-Box 安装路径"
        fi
    else
        local _legacy_gb _first_gb
        _legacy_gb=$(detect_legacy_config_dir 2>/dev/null)
        _first_gb=$(printf '%s\n' "$_legacy_gb" | head -n1)
        if [ -n "$_first_gb" ]; then
            INFO "未找到 alist/g-box 容器，但检测到宿主机上已有配置目录："
            printf '%s\n' "$_legacy_gb" | sed 's/^/      /'
            echo ""
            ask_install_path "$_first_gb" "G-Box 安装路径"
        else
            ask_install_path "/etc/g-box" "G-Box 安装路径"
        fi
    fi
    if [[ -f "${config_dir}/atv.mv.db" ]]; then
        INFO "${Yellow}检测到旧的g-box配置文件！${NC}"
        read -erp "是否使用旧配置数据安装？（默认使用，按N/n清除旧配置）：" use_old_config
        if [[ ${use_old_config} == [Nn] ]]; then
            INFO "${Red}正在清除旧的g-box配置数据...${NC}"
            find "${config_dir}" -maxdepth 1 -type f -name "atv.*" -exec rm -f {} \;
            rm -rf "${config_dir:?}"/{atv,conf,log,index,tvbox} \
                   "${config_dir:?}"/{mounts.bind,alisturl.txt,embyurl.txt,sun-panel.txt,115share_list.txt} > /dev/null 2>&1
            INFO "${Green}旧的g-box配置数据已清除。${NC}"
        else
            INFO "${Green}将使用旧的g-box配置数据进行安装。${NC}"
        fi
    fi

    read -erp "$(INFO "是否打开docker容器管理功能？（y/n）")" open_warn
    if [[ $open_warn == [Yy] ]]; then
        echo -e "${Yellow}风险警示："
        echo -e "打开docker容器管理功能会挂载/var/run/docker.sock！"
        echo -e "想在G-Box首页Sun-Panel中管理docker容器必须打开此功能！！"
        echo -e "想实现G-Box重启自动更新或添加G-Box自定义挂载必须打开此功能！！"
        echo -e "${Red}打开此功能会获取所有容器操作权限，有一定安全风险，确保您有良好的风险防范意识和妥当操作能力，否则不要打开此功能！！！"
        echo -e "如您已打开此功能想要关闭，请重新安装G-Box，重新进行此项选择！${NC}"
        read -erp "$(WARN "是否继续开启docker容器管理功能？（y/n）")" open_sock
    fi

    local extra_volumes=""
    local diy_mount_file="$config_dir/diy_mount.txt"

    # 处理已存在的 diy_mount.txt
    if [ -s "$diy_mount_file" ]; then
        echo -e "\033[1;33m检测到配置目录中存在 diy_mount.txt 文件，包含自定义挂载配置。\033[0m"
        echo -e "${INFO}原文件内容："
        cat "$diy_mount_file" | while IFS=' ' read -r host_path container_path; do
            [[ -n "$host_path" && -n "$container_path" ]] && echo "  - $host_path:$container_path"
        done
        echo -e "${INFO}这些挂载将被添加到 G-Box 容器中。"
        read -erp "$(INFO "是否保留使用这些自定义挂载？（y/n）")" keep_mount

        if [[ $keep_mount == [Yy] ]]; then
            # 解析并验证 diy_mount.txt
            local temp_mounts=()
            local mount_valid=true

            while IFS=' ' read -r host_path container_path; do
                if [[ -z "$host_path" || -z "$container_path" ]]; then
                    continue
                fi

                # 用 -e 不用 -d：允许挂单个文件（.strm / 配置文件），原来以 -d 判定会把合法文件挂载整批丢弃
                if [ ! -e "$host_path" ]; then
                    WARN "宿主机路径 $host_path 不存在，中止处理 diy_mount.txt 文件"
                    mount_valid=false
                    break
                fi

                local reserved_paths=("/app" "/etc" "/sys" "/home" "/mnt" "/bin" "/data" "/dev" "/index" "/jre" "/lib" "/opt" "/proc" "/root" "/run" "/sbin" "/tmp" "/usr" "/var" "/www")
                if [[ " ${reserved_paths[@]} " =~ " $container_path " ]]; then
                    WARN "容器路径 $container_path 是内部保留路径，中止处理 diy_mount.txt 文件"
                    mount_valid=false
                    break
                fi

                temp_mounts+=("-v $host_path:$container_path")
            done < "$diy_mount_file"

            if $mount_valid; then
                for mount in "${temp_mounts[@]}"; do
                    extra_volumes+="$mount "
                done
                INFO "已保留原有自定义挂载配置"
            else
                ERROR "原 diy_mount.txt 文件验证失败，已忽略该文件"
                extra_volumes=""
            fi
        else
            rm -f "$diy_mount_file"
            INFO "已删除原有的 diy_mount.txt 文件"
        fi
    fi

    # 询问是否添加新的自定义挂载
    echo -e "\033[1;33m是否添加其他自定义挂载？\033[0m"
    echo -e "${INFO}自定义挂载允许您将宿主机的目录或文件映射到 G-Box 容器中"
    echo -e "${INFO}例如：将宿主机的 /volume6/video 映射到容器的 /strm"
    read -erp "$(INFO "是否添加自定义挂载？（y/n）")" add_mount

    if [[ $add_mount == [Yy] ]]; then
        local reserved_paths=("/app" "/etc" "/sys" "/home" "/mnt" "/bin" "/data" "/dev" "/index" "/jre" "/lib" "/opt" "/proc" "/root" "/run" "/sbin" "/tmp" "/usr" "/var" "/www")

        while true; do
            echo -e "\n${INFO}请输入挂载配置，格式：宿主机路径:容器路径"
            echo -e "${WARN}示例：/volume6/video:/strm 或 /volume6/video:/strm:ro"
            read -erp "请输入（直接回车结束添加）：" mount_input

            [[ -z "$mount_input" ]] && break

            # 解析输入
            local host_path=$(echo "$mount_input" | cut -d':' -f1)
            local container_path=$(echo "$mount_input" | cut -d':' -f2)
            local mount_opts=$(echo "$mount_input" | cut -d':' -f3-)

            [[ -z "$host_path" || -z "$container_path" ]] && {
                ERROR "输入格式错误，请使用格式：宿主机路径:容器路径"
                continue
            }

            # 检查宿主机路径是否存在
            if [ ! -e "$host_path" ]; then
                echo -e "${WARN}宿主机路径 $host_path 不存在"
                read -erp "$(INFO "是否创建该目录？（y/n）")" create_dir
                if [[ $create_dir == [Yy] ]]; then
                    if mkdir -p "$host_path" 2>/dev/null; then
                        INFO "已创建目录: $host_path"
                    else
                        ERROR "创建目录失败，请检查权限"
                        continue
                    fi
                else
                    INFO "本条添加已作废"
                    continue
                fi
            fi

            # 检查容器路径是否是保留路径
            if [[ " ${reserved_paths[@]} " =~ " $container_path " ]]; then
                ERROR "容器路径 $container_path 是内部保留路径，不允许使用"
                continue
            fi

            # 构建挂载选项
            # 注意：叠加 mount_opts（如 :ro）时必须重新带上 -v，
            # 否则拼进 docker run 后会变成一个裸的 "/host:/ctr:ro"，docker 会把它当镜像名，
            # 而此时旧 g-box 已被 rm -f，安装会彻底失败。
            local mount_str="-v $host_path:$container_path"
            [[ -n "$mount_opts" && "$mount_opts" != "$container_path" ]] && mount_str="-v $host_path:$container_path:$mount_opts"

            # 添加到 extra_volumes
            extra_volumes+="$mount_str "

            # 添加到 diy_mount.txt（格式：宿主机路径 容器路径，用空格分隔）
            mkdir -p "$config_dir"
            echo "$host_path $container_path" >> "$diy_mount_file"

            INFO "已添加挂载: $host_path:$container_path"

            echo -e "\n${INFO}当前已添加的挂载："
            grep -v '^$' "$diy_mount_file" 2>/dev/null | while IFS=' ' read -r h c; do
                [[ -n "$h" && -n "$c" ]] && echo "  - $h:$c"
            done

            read -erp "$(INFO "是否继续添加挂载？（y/n）")" continue_add
            [[ $continue_add != [Yy] ]] && break
        done

        INFO "自定义挂载配置完成"
    fi

    if [[ $open_sock == [Yy] ]]; then
        if [ -S /var/run/docker.sock ]; then
            extra_volumes+="-v /var/run/docker.sock:/var/run/docker.sock"
        else
            WARN "您系统不存在/var/run/docker.sock，可能它在其他位置，请定位文件位置后自行挂载，此脚本不处理特殊情况！"
        fi
    fi

    # 精简版固定关闭内置 sun-panel 导航
    echo "uninstall" > "$config_dir/sun-panel.txt"
    INFO "已设置不使用内置的sun-panel导航（精简版固定关闭）"

    # 小雅资源清单（7.7 KB）
    # 原来直接从 AILG_BASE 拉、超时 30 秒：文件很小，慢的全是连接建立时间，
    # 实测要 2 秒且经常等到上限。改为三个来源依次尝试，第一个命中就停：
    #   ① install.sh 已经通过 GitHub 加速站下好的本地副本（最快，通常在 GBOX_TMP）
    #   ② 加速站现拉一份（走 gh_proxy，与脚本下载同一条通道）
    #   ③ 才回退 AILG_BASE 原源
    local _sr_local="" _sr
    for _sr in "${GBOX_TMP}/share_resources.sh" \
               "$(dirname "$0")/share_resources.sh" \
               "/etc/g-box/share_resources.sh"; do
        [ -s "$_sr" ] && { _sr_local="$_sr"; break; }
    done

    if [ -z "$_sr_local" ]; then
        INFO "正在获取小雅资源清单 share_resources.sh ……"
        # gh_proxy 用 "https://" 表示直连，这种值不能当前缀拼
        local _sr_prefix="" _sr_ok=""
        case "${gh_proxy:-}" in
            https://?*) _sr_prefix="$gh_proxy" ;;
        esac
        if [ -n "$_sr_prefix" ]; then
            curl -sSLf --max-time 8 -o "${GBOX_TMP}/share_resources.sh" \
                "${_sr_prefix}${AILG_BASE}/share_resources.sh" &> /dev/null && _sr_ok=1
        fi
        if [ -z "$_sr_ok" ]; then
            curl -sSLf --max-time 8 -o "${GBOX_TMP}/share_resources.sh" \
                "${AILG_BASE}/share_resources.sh" &> /dev/null && _sr_ok=1
        fi
        [ -n "$_sr_ok" ] && _sr_local="${GBOX_TMP}/share_resources.sh"
    fi

    if [ -n "$_sr_local" ]; then
        # shellcheck disable=SC1090
        source "$_sr_local"
        select_share_resources "$config_dir"
        case "$_sr_local" in
            "${GBOX_TMP}/"*) rm -f "$_sr_local" ;;
        esac
    else
        WARN "未能获取小雅资源清单，跳过分享资源选择（不影响 115 资源使用）"
    fi
    
    ask_proxy_config

    mkdir -p "$config_dir/data"

    # 先把 pg.zip / zx.zip 备好，避免容器内 Java 裸连 GitHub 半途而废
    ensure_pg_zx

    # 让容器内的 Java 也走局域网代理（Java 不读 HTTP_PROXY，需 JVM 系统属性）
    local -a java_proxy_args=()
    local _jvm_opts
    _jvm_opts=$(_build_java_proxy_opts)
    if [ -n "$_jvm_opts" ]; then
        java_proxy_args=(-e "JAVA_TOOL_OPTIONS=${_jvm_opts}")
        INFO "已为 g-box 注入 Java 代理参数：${_jvm_opts}"
    fi

    docker run -d --name=g-box --net=host \
        -v "$config_dir":/data \
        -v "$config_dir/data":/www/data \
        --restart=always \
        ${java_proxy_args[@]+"${java_proxy_args[@]}"} \
        $extra_volumes \
        ailg/g-box:hostmode

    # 镜像的 entrypoint 只放行阿里云盘，115 的 API/CDN 会被丢给代理，
    # 装完立刻补上并重启（v0.1.20）
    patch_entrypoint_noproxy g-box
    deploy_update_url_fixed g-box

    if command -v ip &> /dev/null; then
        localip=$(ip route get 223.5.5.5 2>/dev/null | grep -oE 'src [0-9.]+' | grep -oE '[0-9.]+' | head -1)
    fi
    
    if [ -z "$localip" ]; then
        if command -v ifconfig &> /dev/null; then
            localip=$(ifconfig -a|grep inet|grep -v 172. | grep -v 127.0.0.1|grep -v 169. |grep -v inet6|awk '{print $2}'|tr -d "addr:"|head -n1)
        else
            localip=$(ip address|grep inet|grep -v 172. | grep -v 127.0.0.1|grep -v 169. |grep -v inet6|awk '{print $2}'|tr -d "addr:"|head -n1|cut -f1 -d"/")
        fi
    fi

    echo "http://$localip:5678" > "$config_dir/docker_address.txt"
    [ ! -s $config_dir/infuse_api_key.txt ] && echo "e825ed6f7f8f44ffa0563cddaddce14d" > "$config_dir/infuse_api_key.txt"
    [ ! -s "$config_dir/emby_server.txt" ] && echo "http://127.0.0.1:6908" > "$config_dir/emby_server.txt"

    INFO "${Blue}哇塞！你的G-Box安装完成了！$NC"

    # 登录信息连打 3 遍：手机窄屏 + 上面滚了一屏日志，只打一次基本等于没打，
    # 用户往往是回头翻记录才看到（v0.1.12 改）
    local _li
    for _li in 1 2 3; do
        echo ""
        echo -e "${Green}┌─────────── G-Box 登录信息（第 ${_li}/3 遍）───────────┐${NC}"
        echo -e "${Green}│${NC}  面板地址：${Blue}http://${localip}:4567${NC}"
        echo -e "${Green}│${NC}  用户名　：${Blue}admin${NC}"
        echo -e "${Green}│${NC}  密　码　：${Blue}admin${NC}"
        echo -e "${Green}└──────────────────────────────────────────────┘${NC}"
    done
    echo ""

    INFO "${Blue}如果你没有配置mytoken.txt和myopentoken.txt文件，请登陆\033[1;35mhttp://${localip}:4567\033[0m网页在'账号-详情'中配置！$NC"
}



# ── 小雅启动文件下载代理 ──────────────────────────────────────────────────────
# proxy.txt（宿主 <配置目录>/proxy.txt ↔ 容器 /data/proxy.txt）有两个消费方：
#
# 1) /entrypoint.sh 读它，export 大写 HTTP_PROXY / HTTPS_PROXY。
#    容器里的 /update_data.sh 下载 index.zip / update.zip / tvbox.zip 用的是 curl，
#    curl 认大写变量、对 https 走 CONNECT，所以这条路是有效的。
#    实测（v0.1.17 复核，代理 192.168.0.111:20171）：
#      走代理抓 raw.githubusercontent.com   200 / 0.595s
#      同一条裸连                           200 / 8.58s
#    4 个文件的时间戳与 proxy.txt 的写入时刻吻合，确实靠它下下来的。
#    （旧注释写"busybox wget 只认小写、https 会被回 503"，那是把别处的 wget
#      经验错套到这条链上——这里根本没有 wget。）
#
#    注意 entrypoint 里的 no_proxy 是整体覆盖，v0.1.20 起由 patch_entrypoint_noproxy()
#    在启动后改成 "*.aliyundrive.com,*.115.com,*.115cdn.net"；仍不含 127.0.0.1 / 192.168.*，
#    容器内访问本机地址照样会被丢给代理。
#    当前 download_url.txt 指向的 127.0.0.1:81 没有监听，第一轮必然失败再回退：
#    有代理时只多花不到 1 秒，没代理时这里就是一段白等。
#
# 2) 本脚本（v0.1.10 起）把同一地址翻译成 JVM 系统属性，
#    以 JAVA_TOOL_OPTIONS 注入 g-box 容器，让 Java 侧的 GitHub 请求也走代理，
#    这是 pg.zip / zx.zip 能下下来的前提。
# ──────────────────────────────────────────────────────────────────────
# pg / zx 资源预取（v0.1.10 新增，修 P0）
#
# 病根：g-box 里的 Java 面板下载 pg.zip / zx.zip 时自带 4 个 GitHub 加速站，
# 国内基本全挂，最后裸连 releases 磨上一两个小时，落地是 40 MiB 整的半截垃圾，
# 于是 unzip 报 exit code 9（= zip 文件不存在/不完整），pg / zx 目录永远是空的。
#
# 治法：宿主机先把 zip 下好、用 unzip -t 验过，再交给容器直接解压。
# 走代理优先，其次 GitHub 加速站，最后直连。失败只降级不中断安装。
# ──────────────────────────────────────────────────────────────────────

# 取最近一次 release 的 tag。
# 不用 GitHub API（未认证 60 次/小时，一撞就限流），走两条免限流的路：
#   ① releases/latest 的 302 目标；② releases.atom 的 <id> 字段
_gh_latest_tag() {
    local repo="$1" eff t
    eff=$(curl -s -o /dev/null -w '%{url_effective}' -L --max-time 25 \
        "https://github.com/${repo}/releases/latest" 2>/dev/null)
    case "$eff" in
        */releases/tag/*) echo "${eff##*/}"; return 0 ;;
    esac
    t=$(curl -s --max-time 25 "https://github.com/${repo}/releases.atom" 2>/dev/null \
        | grep -oE 'Repository/[0-9]+/[^<]+' | head -n1 | sed 's#.*/##')
    [ -n "$t" ] && { echo "$t"; return 0; }
    return 1
}

# 从 release 页面抓真实 asset 路径。
# 必须动态抓：pg 是 pg.<tag>.zip，zx 是 zx<tag>.zip（没那个点），
# 而且 zx 的仓库名是大写 ZX —— 硬拼文件名必 404。
_gh_asset_path() {   # $1=repo $2=tag
    local repo="$1" tag="$2" p
    p=$(curl -sL --max-time 25 \
        "https://github.com/${repo}/releases/expanded_assets/${tag}" 2>/dev/null \
        | grep -oE 'href="[^"]*/releases/download/[^"]*\.zip"' | head -n1 \
        | sed -E 's/^href="//; s/"$//')
    [ -n "$p" ] && echo "$p"
}

# $1=url $2=输出文件 $3=代理(可空)
_curl_fetch() {
    if [ -n "$3" ]; then
        curl -fL -x "$3" --retry 2 --retry-delay 2 --connect-timeout 15 \
             --max-time 3600 -o "$2" "$1" 2>/dev/null
    else
        curl -fL --retry 2 --retry-delay 2 --connect-timeout 15 \
             --max-time 3600 -o "$2" "$1" 2>/dev/null
    fi
}

ensure_pg_zx() {
    if [ -z "${config_dir:-}" ]; then
        WARN "配置目录未就绪，跳过 pg/zx 预取"
        return 0
    fi
    local data_dir="${config_dir}/data"
    mkdir -p "$data_dir" || return 0

    if ! command -v unzip >/dev/null 2>&1; then
        WARN "宿主机没有 unzip，跳过 pg/zx 预取（容器内会自行处理）"
        return 0
    fi

    local proxy_url=""
    [ -s "${config_dir}/proxy.txt" ] && \
        proxy_url=$(head -n1 "${config_dir}/proxy.txt" | tr -d ' \r\n')

    # gh_proxy 用 "https://" 表示直连，这种值不能当加速站前缀拼
    local accel_prefix=""
    case "${gh_proxy:-}" in
        https://?*) accel_prefix="$gh_proxy" ;;
    esac

    local name repo tag base zip tmp ok cand
    for name in pg zx; do
        case "$name" in
            pg) repo="power721/pg" ;;
            zx) repo="power721/ZX" ;;
        esac
        zip="${data_dir}/${name}.zip"

        if [ -f "$zip" ] && unzip -tq "$zip" >/dev/null 2>&1; then
            INFO "${name}.zip 已存在且完整，跳过"
            continue
        fi
        if [ -f "$zip" ]; then
            WARN "${name}.zip 已损坏（$(du -h "$zip" 2>/dev/null | cut -f1)），删除重下"
            rm -f "$zip"
        fi

        tag=$(_gh_latest_tag "$repo")
        if [ -z "$tag" ]; then
            WARN "取不到 ${repo} 的版本号，跳过 ${name}（相关功能本次不可用）"
            continue
        fi

        local apath
        apath=$(_gh_asset_path "$repo" "$tag")
        if [ -z "$apath" ]; then
            WARN "取不到 ${repo} ${tag} 的资源文件名，跳过 ${name}"
            continue
        fi
        base="https://github.com${apath}"
        tmp="${zip}.part"
        ok=""

        INFO "${name} 目标版本 ${tag}，开始预取……"

        # 通道纪律：GitHub 文件优先走 GitHub 加速站，其次直连，
        # 局域网代理是第三顺位兜底（它的本职是给容器内 Java 用，不在宿主机环节抢戏）
        local -a accels=()
        [ -n "$accel_prefix" ] && accels+=("${accel_prefix}${base}")
        accels+=("https://ghfast.top/${base}" "https://github.tbedu.top/${base}" "https://tvv.tw/${base}")
        local -a cands=("${accels[@]}" "$base")

        for cand in "${cands[@]}"; do
            [ -z "$cand" ] && continue
            rm -f "$tmp"
            if _curl_fetch "$cand" "$tmp" ""; then ok=1; break; fi
        done

        # 加速站和直连全废，才借用局域网代理
        if [ -z "$ok" ] && [ -n "$proxy_url" ]; then
            INFO "GitHub 加速站与直连均未成功，最后改走局域网代理"
            for cand in "${cands[@]}"; do
                [ -z "$cand" ] && continue
                rm -f "$tmp"
                if _curl_fetch "$cand" "$tmp" "$proxy_url"; then ok=1; break; fi
            done
        fi

        if [ -n "$ok" ] && unzip -tq "$tmp" >/dev/null 2>&1; then
            mv -f "$tmp" "$zip"
            # Java 可能从 /data 或 /www/data 取，两处都放一份；
            # 同一分区用硬链接，省掉第二份 100 MB
            ln -f "$zip" "${config_dir}/${name}.zip" 2>/dev/null || \
                cp -f "$zip" "${config_dir}/${name}.zip" 2>/dev/null
            INFO "✅ ${name}.zip 就绪（$(du -h "$zip" | cut -f1)），校验通过"
        else
            rm -f "$tmp"
            WARN "❌ ${name}.zip 预取失败或校验不通过，${name} 功能本次不可用（不影响 Emby 播放）"
        fi
    done
}

# 把 proxy.txt 里的局域网代理翻译成 JVM 系统属性。
# Java 不读 HTTP_PROXY 环境变量，只认 -Dhttp.proxyHost 这一套；
# 用它还能让面板里其他 GitHub 请求一起走通。
_build_java_proxy_opts() {
    local proxy_url=""
    [ -s "${config_dir}/proxy.txt" ] && \
        proxy_url=$(head -n1 "${config_dir}/proxy.txt" | tr -d ' \r\n')
    [ -z "$proxy_url" ] && return 0

    local host port
    host=$(echo "$proxy_url" | sed -E 's#^[a-z]+://##; s#/.*$##; s#:.*$##')
    port=$(echo "$proxy_url" | sed -E 's#^[a-z]+://##; s#/.*$##' | grep -oE ':[0-9]+$' | tr -d ':')
    [ -z "$port" ] && port="7890"
    [ -z "$host" ] && return 0

    # nonProxyHosts 不支持 CIDR，只能用 * 通配；本机与内网段全部直连
    # *.115cdn.net 与 *.115.com 是两个域，115 的 CDN 直链在 cdnfhnfile.115cdn.net 下，
    # 只写 *.115.com 盖不住（v0.1.20 补）
    local nph="localhost|127.*|0.0.0.0|10.*|172.*|192.168.*|*.aliyundrive.com|*.115.com|*.115cdn.net|*.xiaoya.pro|*.fnnas.xx.kg"
    echo "-Dhttp.proxyHost=${host} -Dhttp.proxyPort=${port} -Dhttps.proxyHost=${host} -Dhttps.proxyPort=${port} -Dhttp.nonProxyHosts=${nph}"
}

# ── 给容器 entrypoint 的 no_proxy 补 115（v0.1.20 新增）──────────────────────
# 镜像里的 /entrypoint.sh 是硬赋值，不是默认值写法：
#     if [ -f /data/proxy.txt ]; then
#         proxy_url=$(head -n1 /data/proxy.txt)
#         export HTTP_PROXY=$proxy_url
#         export HTTPS_PROXY=$proxy_url
#         export no_proxy="*.aliyundrive.com"     # ← 整体覆盖
#     fi
# 因为带了 `if` 且是裸赋值，`docker run -e no_proxy=...` 传进去会被这行盖掉，
# 只能改文件本身。它只放行阿里云盘，115 的 API 与 CDN 全部被丢给 HTTP_PROXY。
#
# 实测（NAS 192.168.0.111，代理 192.168.0.111:20171）：
#   115 取链首次（alist 5678 /d/ 第一次请求）  补丁前 9.9~13.0s → 补丁后 4.8~8.0s
#   115 CDN 直连 3.3~3.6MB/s，走代理 1.0~1.5MB/s（慢约 3 倍，TTFB 慢 3~19 倍）
#   115 API 本身：115.com 200/0.80s、proapi.115.com 200/0.25s，直连全通
#
# 这是"白名单直连"：列进去的域名根本不经过代理，代理挂掉也不影响它们。
# 所以这条补丁是**减少**对代理的依赖，不是增加——代理不通或没有分流规则时更稳，
# 而不是更容易坏。
#
# 注意：entrypoint 只在容器启动时读一次，改完必须 restart 才生效。
# ──────────────────────────────────────────────────────────────────────────
GBOX_NOPROXY_ADD="*.115.com,*.115cdn.net"

patch_entrypoint_noproxy() {   # $1=容器名（默认 g-box）
    local c="${1:-g-box}"
    local line

    # 容器没在跑就没法 exec，直接跳过（容器重建后下次启动会再调）
    if ! docker ps --format '{{.Names}}' 2>/dev/null | grep -qx "$c"; then
        WARN "容器 ${c} 未运行，跳过 entrypoint no_proxy 补丁"
        return 1
    fi

    line=$(docker exec "$c" sh -c 'grep -m1 "export no_proxy=" /entrypoint.sh' 2>/dev/null)
    if [ -z "$line" ]; then
        # 镜像改版后这行没了，不硬塞，免得改坏入口脚本
        WARN "entrypoint.sh 里找不到 no_proxy 行，跳过补丁（镜像可能已改版）"
        return 1
    fi

    case "$line" in
        *115cdn.net*)
            INFO "entrypoint 的 no_proxy 已包含 115，无需补丁"
            return 0
            ;;
    esac

    # 保留一份原始文件，便于对照和回滚
    docker exec "$c" cp -n /entrypoint.sh /entrypoint.sh.orig >/dev/null 2>&1

    if docker exec "$c" sed -i \
            's|export no_proxy="\*\.aliyundrive\.com"|export no_proxy="*.aliyundrive.com,*.115.com,*.115cdn.net"|' \
            /entrypoint.sh >/dev/null 2>&1 \
        && docker exec "$c" sh -c 'grep -q "115cdn.net" /entrypoint.sh' 2>/dev/null; then
        INFO "已为 entrypoint 的 no_proxy 补上 115：${GBOX_NOPROXY_ADD}"
    else
        WARN "entrypoint 的 no_proxy 补丁失败，容器继续用原来的配置（不影响主流程）"
        return 1
    fi

    # 存一份到宿主配置目录，重装后 docker cp 回去即可恢复
    if [ -n "${config_dir:-}" ] && [ -d "$config_dir" ]; then
        docker cp "$c:/entrypoint.sh" "$config_dir/entrypoint.sh.fixed" >/dev/null 2>&1 \
            && INFO "已备份到 ${config_dir}/entrypoint.sh.fixed"
    fi

    # entrypoint 只在启动时读一次，不重启等于没改
    INFO "重启 ${c} 使 no_proxy 生效……"
    if docker restart "$c" >/dev/null 2>&1; then
        INFO "容器已重启，no_proxy 生效"
    else
        WARN "容器重启失败，请手动执行 docker restart ${c}"
        return 1
    fi
    return 0
}

# 容器内的 nginx 模板注入脚本被上游写死成 http.d.okvX.zip，模板包一换版本号
# 就静默失效（表现是"面板填了外网地址但不生效"，且没有任何报错）。
# 这里下发一份加固版：自动取版本号最大的模板包、每步失败非零退出、reload 前先 nginx -t。
# 原来靠手工跑 restore_update_url.sh 维持，v0.1.20 起容器重建后自动重投。
deploy_update_url_fixed() {   # $1=容器名（默认 g-box）
    local c="${1:-g-box}"
    local src want got

    if ! docker ps --format '{{.Names}}' 2>/dev/null | grep -qx "$c"; then
        WARN "容器 ${c} 未运行，跳过 update_url 加固"
        return 1
    fi

    src="${GBOX_TMP:-/tmp}/update_url.hardened.sh"
    cat > "$src" <<'GBOX_UPDATE_URL_EOF'
#!/bin/bash
# nginx 模板注入脚本（gbox-lite 加固版）
# 相对 ailg 原版的改动：
#   1. 不再硬编码 okvX，自动选取 /var/lib 下版本号最大的 http.d.okv*.zip
#   2. 每一步失败即退出非零，不再静默"成功"
#   3. reload 前先 nginx -t 校验，模板坏了不会把 nginx 带崩

set -u

ZIP=$(ls -1 /var/lib/http.d.okv*.zip 2>/dev/null | sort -V | tail -n 1)
if [ -z "$ZIP" ]; then
    echo "[update_url] ERROR: 未找到 /var/lib/http.d.okv*.zip" >&2
    exit 11
fi
echo "[update_url] 使用模板包: $ZIP"

rm -rf /var/lib/temp
mkdir -p /var/lib/temp || exit 12
cd /var/lib/temp || exit 12

if ! unzip -oq "$ZIP"; then
    echo "[update_url] ERROR: 解压失败 $ZIP" >&2
    cd / && rm -rf /var/lib/temp
    exit 13
fi

for f in externalUrl.js config/constant-mount.js; do
    if [ ! -f "/var/lib/temp/$f" ]; then
        echo "[update_url] ERROR: 模板缺少 $f" >&2
        cd / && rm -rf /var/lib/temp
        exit 14
    fi
done

if [ -s /data/embyurl.txt ]; then
    embyurl=$(head -n1 /data/embyurl.txt)
    sed -i "s#_userEmbyUrl#$embyurl#g" /var/lib/temp/externalUrl.js
else
    sed -i "s#_userEmbyUrl##g" /var/lib/temp/externalUrl.js
fi

if [ -s /data/jellyfinurl.txt ]; then
    jellyfinurl=$(head -n1 /data/jellyfinurl.txt)
    sed -i "s#_userJellyfinUrl#$jellyfinurl#g" /var/lib/temp/externalUrl.js
else
    sed -i "s#_userJellyfinUrl##g" /var/lib/temp/externalUrl.js
fi

if [ -s /data/alisturl.txt ]; then
    alisturl=$(head -n1 /data/alisturl.txt)
    sed -i "s#_alistUrl#$alisturl#g" /var/lib/temp/externalUrl.js
    sed -i "s#_alistUrl#$alisturl#g" /var/lib/temp/config/constant-mount.js
fi

cp -f /var/lib/temp/externalUrl.js /etc/nginx/http.d/externalUrl.js || exit 15
cp -f /var/lib/temp/config/constant-mount.js /etc/nginx/http.d/config/constant-mount.js || exit 16

cd / && rm -rf /var/lib/temp

if ! nginx -t 2>/dev/null; then
    echo "[update_url] ERROR: nginx -t 校验失败，未执行 reload" >&2
    exit 17
fi

nginx -s reload || exit 18
echo "[update_url] OK"
GBOX_UPDATE_URL_EOF

    if [ ! -s "$src" ]; then
        WARN "update_url 加固版写入失败，跳过"
        return 1
    fi

    want=$(md5sum "$src" 2>/dev/null | awk '{print $1}')
    got=$(docker exec "$c" md5sum /usr/bin/update_url.sh 2>/dev/null | awk '{print $1}')
    if [ -n "$want" ] && [ "$want" = "$got" ]; then
        INFO "update_url.sh 已是加固版，无需部署"
        return 0
    fi

    if docker cp "$src" "$c:/usr/bin/update_url.sh" >/dev/null 2>&1 \
        && docker exec "$c" chmod 755 /usr/bin/update_url.sh >/dev/null 2>&1; then
        INFO "已部署 update_url.sh 加固版（模板包自动选版本、失败非零、reload 前校验）"
        return 0
    fi

    WARN "update_url.sh 加固版部署失败，容器继续用上游原版（不影响主流程）"
    return 1
}

# 校验代理是否"真的能翻"。
# v0.1.10 起改测 raw.githubusercontent.com —— 代理的用途就是让容器够到 GitHub 那条兜底链，
# 而 data.xiaoya.pro 是国内域名，带分流规则的代理（v2raya / Clash）永远直连通过，
# 用它做校验只会得到假阳性。
check_lan_proxy() {
    local proxy_url="$1"
    local out
    out=$(curl -s --max-time 15 -x "$proxy_url" \
        "https://raw.githubusercontent.com/xiaoyaliu00/data/main/version.txt" 2>/dev/null)
    echo "$out" | grep -qE '^[0-9]+(\.[0-9]+)+$'
}

ask_proxy_config() {
    local proxy_file="${config_dir}/proxy.txt"
    local proxy_url="" ans=""

    # 非交互环境直接跳过，避免管道安装时卡住
    [ ! -t 0 ] && return 0

    echo ""
    echo -e "${Blue}────────────── 小雅启动文件下载代理（可选） ──────────────${NC}"
    INFO "小雅每次启动会核对并更新 4 个文件："
    INFO "  index.zip（17MB）/ update.zip / tvbox.zip / strm.zip"
    INFO "官方源 data.xiaoya.pro 在国内直连常只有 1~2 KB/s，"
    INFO "而容器下载超时只有 10 分钟，往往下不完就失败、回滚旧索引。"
    INFO "如果局域网里有代理（Clash / v2rayN / v2raya 等），可以让这 4 个文件走代理下载。"
    INFO "${Yellow}也会一并交给 g-box 的 Java 面板，用于下载 pg/zx 资源包。${NC}"
    INFO "${Yellow}115 / 阿里云盘的请求不会走这个代理。${NC}"
    echo ""

    if [ -s "$proxy_file" ]; then
        proxy_url=$(head -n1 "$proxy_file" | tr -d ' \r\n')
        INFO "检测到已配置代理：${Green}${proxy_url}${NC}"
        read -erp "$(WARN "是否修改？（Y/N）")" ans
        ans=$(echo "$ans" | tr -d ' \r\n')
        if [[ ! ${ans:0:1} == [Yy] ]]; then
            INFO "保留原有配置，跳过"
            return 0
        fi
    else
        read -erp "$(WARN "是否配置代理？（Y/N，直接回车跳过）")" ans
        ans=$(echo "$ans" | tr -d ' \r\n')
        if [[ ! ${ans:0:1} == [Yy] ]]; then
            INFO "已跳过。以后需要的话，往这个文件写一行代理地址即可："
            INFO "  ${Green}${proxy_file}${NC}"
            return 0
        fi
    fi

    while true; do
        echo -e "$(INFO "代理地址（如 http://192.168.1.100:7890）")"
        read -r proxy_url
        proxy_url=$(echo "$proxy_url" | tr -d ' \r\n')
        if [ -z "$proxy_url" ]; then
            INFO "未输入，跳过"
            return 0
        fi
        # 允许省略 http://
        case "$proxy_url" in
            http://*|https://*) ;;
            *) proxy_url="http://${proxy_url}" ;;
        esac
        proxy_url="${proxy_url%/}"
        if ! echo "$proxy_url" | grep -qE '^https?://[^/]+:[0-9]{1,5}$'; then
            ERROR "格式不对，应为 http://IP:端口"
            continue
        fi
        break
    done

    WARN "正在测试代理连通性……"
    if check_lan_proxy "$proxy_url"; then
        INFO "代理可用"
    else
        WARN "通过该代理访问小雅源没成功（也可能只是源本身慢）。"
        read -erp "$(WARN "是否仍然保存？（Y/N）")" ans
        ans=$(echo "$ans" | tr -d ' \r\n')
        if [[ ! ${ans:0:1} == [Yy] ]]; then
            INFO "已放弃保存"
            return 0
        fi
    fi

    echo "$proxy_url" > "$proxy_file"
    INFO "已写入 ${Green}${proxy_file}${NC}"
    INFO "容器启动时会自动读取，重启 G-Box 后生效"
}

choose_mirrors() {
    [ -z "${config_dir}" ] && get_config_path

    # v0.1.12：精简为 5 个实测可用源；并行测速；凑够 2 个通过验证立刻停。
    # 原实现是 11 个源串行、每个测 3 次 curl 再加一次 docker pull，最坏要 3 分钟以上。
    local mirrors=("${GBOX_DOCKER_MIRRORS[@]}")

    if [ -s "${config_dir}/docker_mirrors.txt" ]; then
        INFO "已有镜像源配置，跳过测速：${config_dir}/docker_mirrors.txt"
        sed 's/^/      /' "${config_dir}/docker_mirrors.txt"
        return 0
    fi

    echo -e "\033[1;32m正在并行测速 Docker 镜像源（共 ${#mirrors[@]} 个）……\033[0m"
    local start_time=$SECONDS
    local tmpd="${GBOX_TMP:-/tmp}/.gbx_mir_$$"
    rm -rf "$tmpd"
    mkdir -p "$tmpd"

    local pids=() m
    for m in "${mirrors[@]}"; do
        (
            local out code t
            out=$(curl -s -o /dev/null -w '%{http_code}|%{time_total}' \
                -H "Accept: ${GBOX_MIRROR_ACCEPT}" \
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

    local i=0 frames=('|' '/' '-' '\')
    while :; do
        local running=0 p
        for p in "${pids[@]}"; do
            kill -0 "$p" 2>/dev/null && running=$((running + 1))
        done
        [ $running -eq 0 ] && break
        printf "\r\033[2K  %s 镜像源测速中…… 剩余 %d 个（已用 %ds）" \
            "${frames[$((i % 4))]}" "$running" "$((SECONDS - start_time))"
        i=$((i + 1))
        sleep 0.2
    done
    wait 2>/dev/null
    printf "\r\033[2K"

    local ranked
    ranked=$(cat "${tmpd}"/* 2>/dev/null | sort -n | awk '{print $2}')
    rm -rf "$tmpd"

    if [ -z "$ranked" ]; then
        echo -e "\033[1;31m所有镜像源均不可达，将保持直连。请检查网络后重新运行脚本。\033[0m"
        return 1
    fi

    # 按响应速度从快到慢做真实拉取验证，凑够 2 个立刻停
    local picked=() src
    if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
        INFO "按响应速度做真实拉取验证（凑够 2 个即停）"
        while IFS= read -r src; do
            [ -z "$src" ] && continue
            [ ${#picked[@]} -ge 2 ] && break
            printf "\r\033[2K  验证 %s ……" "$src"
            if timeout 90 docker pull "${src}/library/hello-world:latest" >/dev/null 2>&1; then
                picked+=("$src")
                docker rmi "${src}/library/hello-world:latest" >/dev/null 2>&1
            fi
        done <<< "$ranked"
        printf "\r\033[2K"
    else
        INFO "当前环境没有可用的 docker，按响应速度直接取前 2 个"
        while IFS= read -r src; do
            [ -z "$src" ] && continue
            picked+=("$src")
            [ ${#picked[@]} -ge 2 ] && break
        done <<< "$ranked"
    fi

    if [ ${#picked[@]} -eq 0 ]; then
        echo -e "\033[1;31m候选源均未通过拉取验证，将保持直连。\033[0m"
        return 1
    fi

    mkdir -p "$config_dir" 2>/dev/null
    printf '%s\n' "${picked[@]}" > "${config_dir}/docker_mirrors.txt"
    echo -e "\033[1;32m已选取 ${#picked[@]} 个可用镜像源 → ${config_dir}/docker_mirrors.txt\033[0m"
    sed 's/^/      /' "${config_dir}/docker_mirrors.txt"

    local execution_time=$((SECONDS - start_time))
    echo "镜像源测速用时：$((execution_time / 60)) 分 $((execution_time % 60)) 秒"
    if [ -t 0 ]; then
        read -n 1 -s -p "$(echo -e "\033[1;32m按任意键继续！\n\033[0m")"
    fi
}


fuck_docker() {
    # 由 install.sh 启动时，网络检测与加速配置已在安装阶段完成
    # 结论通过 GBOX_NET_READY / skip_choose_mirror / gh_proxy 传进来，这里不再重复探测
    if [ "${GBOX_NET_READY:-}" = "1" ]; then
        INFO "网络环境已在安装阶段检测完成，跳过重复探测"
        return 0
    fi
    clear
    echo -e "\n"
    echo -e "———————————————————————————————————— \033[1;33mA  I  老  G\033[0m —————————————————————————————————"
    echo -e "\033[1;37m1、启动时先实测 Docker Hub 与 GitHub 的连通性，两者都能直连就跳过全部加速配置。\033[0m"
    echo -e "\033[1;37m2、直连不通时询问是否启用加速源；同意后自动测速，挑选连接性最好的 docker 镜像代理。\033[0m"
    echo -e "\033[1;37m3、镜像代理保存在配置目录的 docker_mirrors.txt，一行一个，越靠前优先级越高。\033[0m"
    echo -e "\033[1;37m4、GitHub 加速站结果记忆到 gh_proxy.txt，失效后下次运行自动重测。\033[0m"
    echo -e "\033[1;37m5、代理测速通常 2-3 分钟，某个代理卡很久可按 CTRL+C 中断后检查网络重试（如 DNS 异常）。\033[0m"
    echo -e "——————————————————————————————————————————————————————————————————————————————————"
    echo -e ""

    INFO "正在检测网络环境（两项并行探测，最坏约 45 秒）……"
    local hub_ok=0 gh_ok=0
    local _tmpd="${GBOX_TMP:-/tmp}"
    local _ghf="${_tmpd}/.gbx_gh_$$" _hubf="${_tmpd}/.gbx_hub_$$"
    rm -f "$_ghf" "$_hubf"
    # 并行探测：两项互不依赖，串行会让等待翻倍
    ( check_github_direct    && : > "$_ghf"  ) &
    local _p_gh=$!
    ( check_dockerhub_direct && : > "$_hubf" ) &
    local _p_hub=$!
    wait $_p_gh $_p_hub 2>/dev/null
    [ -f "$_ghf" ]  && gh_ok=1
    [ -f "$_hubf" ] && hub_ok=1
    rm -f "$_ghf" "$_hubf"

    # 把 GitHub 探测结论传给 setup_gh_proxy，避免它再花 45 秒重探一遍
    export GBOX_GH_DIRECT=$gh_ok

    if [ $hub_ok -eq 1 ]; then
        INFO "Docker Hub  直连可用"
    else
        WARN "Docker Hub  直连不通"
    fi
    if [ $gh_ok -eq 1 ]; then
        INFO "GitHub      直连可用"
    else
        WARN "GitHub      直连不通"
    fi
    echo -e ""

    # 两项都通：完全跳过加速配置
    if [ $hub_ok -eq 1 ] && [ $gh_ok -eq 1 ]; then
        INFO "网络畅通，跳过全部加速配置"
        skip_choose_mirror="Y"
        export skip_choose_mirror
        gh_proxy="https://"
        return 0
    fi

    # 有不通用：一次问清，不再逐项打断
    local use_accel="Y"
    if [ -t 0 ]; then
        read -erp "$(echo -e "\033[1;32m检测到直连不通，是否启用加速源优化拉取速度？[Y/n]\n\033[0m")" use_accel
    else
        # 非交互（管道/自动化）时也接受输入，3 秒内无输入则默认启用加速
        read -t 3 use_accel 2>/dev/null || true
    fi
    [ -z "$use_accel" ] && use_accel="Y"

    if [[ "$use_accel" == [Nn] ]]; then
        WARN "已选择直连，本次不使用任何加速源"
        WARN "若后续拉取失败，删除 ${config_dir}/docker_mirrors.txt 后重新运行即可再次询问"
        skip_choose_mirror="Y"
        export skip_choose_mirror
        gh_proxy="https://"
        return 0
    fi

    # 只给不通的那一项配加速，已通的保持直连
    echo -e ""
    if [ $hub_ok -eq 0 ]; then
        choose_mirrors
    else
        skip_choose_mirror="Y"
        export skip_choose_mirror
        INFO "Docker Hub 直连可用，跳过镜像测速"
    fi

    echo -e ""
    if [ $gh_ok -eq 0 ]; then
        setup_gh_proxy
    else
        gh_proxy="https://"
        INFO "GitHub 直连可用，跳过加速站"
    fi
}

update_gbox() {
    INFO "正在更新G-Box容器……"
    image_name="ailg/g-box:hostmode"
    docker_name="$(docker ps -a | grep -E 'ailg/g-box' | awk '{print $NF}' | head -n1)"
    if [ -z "${docker_name}" ]; then
        WARN "您未安装G-Box容器，是否立即安装？（Y/N）  " && read -r -n 1 get_install
        case $get_install in
        [Yy]*)
            user_gbox
            exit 0
            ;;
        *) exit 0 ;;
        esac
    fi
    
    if [ -n "${docker_name}" ]; then
        check_version_and_backup "" "${docker_name}"
    fi
    
    if update_ailg "${image_name}"; then
        echo "$(date): ${image_name} 镜像更新完成！"
    else
        ERROR "更新 ${image_name} 镜像失败，将为您恢复旧镜像和容器……"
    fi
}

update_data() {
    INFO "正在更新小雅的data文件……"
    docker_name="$(docker ps -a | grep -E 'ailg/g-box' | awk '{print $NF}' | head -n1)"
    if [ -n "${docker_name}" ]; then
        local url_base="${AILG_BASE}/"
        local files=("version.txt" "index.zip" "update.zip" "tvbox.zip" "strm.zip")
        local download_dir="/www/data"

        mkdir -p "${GBOX_TMP:?}/data" || return 1
        cd "${GBOX_TMP:?}/data" || return 1
        [ "$(pwd)" = "${GBOX_TMP:?}/data" ] || { ERROR "无法进入 ${GBOX_TMP}/data，已中止"; return 1; }
        rm -rf "${GBOX_TMP:?}/data"/*

        all_success=1
        for file in "${files[@]}"; do
            # 下载文件（重试3次）
            for ((i=1; i<=3; i++)); do
                if curl -s --speed-time 60 --speed-limit 1024 -o "${file}" "${url_base}${file}"; then
                    # 验证文件
                    if [[ ${file} == *.zip ]]; then
                        if unzip -t "${file}" >/dev/null 2>&1; then
                            INFO "${file}下载并验证成功"
                            break
                        else
                            WARN "${file}验证失败，重试... ($i/3)"
                            rm -f "${file}"
                        fi
                    else
                        if [ -z "$(cat "${file}" | tr -d '0-9.\n')" ]; then
                            INFO "${file}下载成功"
                            break
                        else
                            WARN "${file}内容格式错误，重试... ($i/3)"
                            rm -f "${file}"
                        fi
                    fi
                else
                    WARN "${file}下载失败，重试... ($i/3)"
                fi

                # 最后一次重试失败
                if [ $i -eq 3 ] && [ ! -f "${file}" ]; then
                    all_success=0
                    ERROR "${file}下载失败，程序退出！"
                    exit 1
                fi
            done

            # 复制到容器
            if [ -f "${file}" ]; then
                docker exec ${docker_name} mkdir -p ${download_dir}
                docker cp ${file} ${docker_name}:${download_dir}
            fi
        done

        if [[ ${all_success} -eq 1 ]]; then
            INFO "所有文件更新成功，正在为您重启G-Box容器……"
            docker restart ${docker_name}
            INFO "G-Box容器已成功重启，请检查！"
        else
            ERROR "部分文件下载失败，程序退出！"
            exit 1
        fi
    else
        ERROR "未找到G-Box容器，程序退出！"
        exit 1
    fi
}

temp_gbox() {
    INFO "正在使用临时方法更新/安装G-Box容器……"
    [ -z "${config_dir}" ] && get_config_path
    docker_name="$(docker ps -a | grep -E 'ailg/g-box' | awk '{print $NF}' | head -n1)" 
    docker_name="${docker_name:-g-box}"
    
    if docker ps -a | grep -q "$docker_name"; then
        check_version_and_backup "" "$docker_name"
    fi

    local gb_version=""
    if [ -n "$1" ]; then
        gb_version_tag="$1"
        if ! [[ "${gb_version_tag}" =~ ^([0-9]{6})$ ]]; then
            ERROR "输入的GB版本号格式不正确，请输入正确的GB版本号！"
            exit 1
        fi  
    else
        INFO "正在检测 G-Box 最新版本（最多等 20 秒）..."
        for i in {1..3}; do
            gb_version=$(curl -sSLf --max-time 20 ${AILG_BASE}/GB_version)
        if [[ "${gb_version}" =~ ^GB\.([0-9]{6})\.[0-9]{4}$ ]]; then
            gb_version_tag="${BASH_REMATCH[1]}"
            break
        fi
            sleep 1
        done
    fi

    if [ -z "$gb_version_tag" ]; then
        ERROR "无法获取有效的GB版本号，程序退出！"
        exit 1
    fi

    read -erp "$(INFO "是否打开docker容器管理功能？（y/n）")" open_warn
    if [[ $open_warn == [Yy] ]]; then
        echo -e "${Yellow}风险警示："
        echo -e "打开docker容器管理功能会挂载/var/run/docker.sock！"
        echo -e "想在G-Box首页Sun-Panel中管理docker容器必须打开此功能！！"
        echo -e "想实现G-Box重启自动更新或添加G-Box自定义挂载必须打开此功能！！"
        echo -e "${Red}打开此功能会获取所有容器操作权限，有一定安全风险，确保您有良好的风险防范意识和妥当操作能力，否则不要打开此功能！！！"
        echo -e "如您已打开此功能想要关闭，请重新安装G-Box，重新进行此项选择！${NC}"
        read -erp "$(WARN "是否继续开启docker容器管理功能？（y/n）")" open_sock
    fi

    docker rm -f ${docker_name}
    docker rmi ailg/g-box:hostmode
    INFO "正在为您拉取G-Box临时镜像……"
    if docker_pull "ailg/g-box:${gb_version_tag}" &> /dev/null; then
        INFO "G-Box镜像更新成功，正在为您安装/更新G-Box容器……"
        docker tag "ailg/g-box:${gb_version_tag}" ailg/g-box:hostmode
    else
        ERROR "G-Box镜像更新失败，程序退出！"
        exit 1
    fi

    if [[ $open_sock == [Yy] ]]; then
        docker run -d --name="${docker_name}" --net=host \
            -v "$config_dir":/data \
            -v "$config_dir/data":/www/data \
            -v /var/run/docker.sock:/var/run/docker.sock \
            --restart=always \
            ailg/g-box:hostmode
    else
        docker run -d --name="${docker_name}" --net=host \
            -v "$config_dir":/data \
            -v "$config_dir/data":/www/data \
            --restart=always \
            ailg/g-box:hostmode
    fi

    [ $? -eq 0 ] && INFO "G-Box容器用临时镜像成功安装/更新，但下次重启仍会更新标准版镜像，可关闭重启自动更新功能，确认网络可正常更新后再打开！" || ERROR "G-Box容器安装/更新失败，程序退出！"

    patch_entrypoint_noproxy "${docker_name}"
    deploy_update_url_fixed "${docker_name}"
}

function temp_lgkp() {
    # 检查是否已安装g-box
    docker_name="$(docker ps -a | grep -E 'ailg/g-box' | awk '{print $NF}' | head -n1)"
    if [ -z "${docker_name}" ]; then
        WARN "您未安装G-Box容器，是否立即安装？（Y/N）  " && read -r -n 1 get_install
        case $get_install in
        [Yy]*)
            user_gbox
            exit 0
            ;;
        *) exit 0 ;;
        esac
    fi
    
    # 确认G-Box已安装后，提取docker_address
    docker_address=$(docker exec g-box bash -c "head -n1 /data/docker_address.txt")
    
    # 执行curl操作验证115 cookie是否正常
    INFO "正在验证G-Box和115 cookie状态..."
    remote_size=$(curl -sL -r 0-0 -D - -o /dev/null --max-time 10 "$docker_address/d/ailg_jf/115/gbox_intro.mp4" | grep -i "Content-Range" | cut -d'/' -f2 | tr -d '\r')
    
    if [[ -z "$remote_size" ]] || [[ "$remote_size" -ne 17675105 ]]; then
        ERROR "G-Box或115 cookie验证失败，remote_size: $remote_size，期望值: 17675105，请检查G-Box和115配置后重试！"
        exit 1
    fi
    
    INFO "G-Box和115 cookie验证成功！"
    
    # 检查是否已安装老G的速装小雅emby
    emby_installed=false
    emby_list=()
    emby_order=()

    if command -v mktemp > /dev/null; then
        temp_file=$(mktemp)
    else
        temp_file="${GBOX_TMP}/tmp_img"
    fi
    docker ps -a | grep -E "emby/embyserver|amilys/embyserver" | awk '{print $1}' > "$temp_file"

    local container_name  # 声明为局部变量
    local image_name      # 声明为局部变量
    while read -r container_id; do
        if docker inspect --format '{{ range .Mounts }}{{ println .Source .Destination }}{{ end }}' $container_id | grep -qE "/xiaoya$ /media|\.img /media\.img"; then
            # 检查镜像名是否包含emby
            image_name=$(docker inspect --format '{{.Config.Image}}' "$container_id")
            if [[ "$image_name" == *"emby"* ]]; then
                container_name=$(docker ps -a --format '{{.Names}}' --filter "id=$container_id")
                
                # 获取所有挂载信息
                mount_info=$(docker inspect --format '{{ range .Mounts }}{{ println .Source .Destination }}{{ end }}' $container_id)
                
                # 分别提取 media.img 的主机路径
                host_path=$(echo "$mount_info" | grep "\.img /media\.img$" | awk '{print $1}')
                
                # 如果没有找到 .img 文件，则查找 /xiaoya 挂载
                if [ -z "$host_path" ]; then
                    host_path=$(echo "$mount_info" | grep "/xiaoya$ /media$" | awk '{print $1}')
                fi
                
                # 构建存储结构
                if [ -n "$host_path" ]; then
                    emby_list+=("$container_name:$host_path:")
                    emby_order+=("$container_name")
                    emby_installed=true
                fi
            fi
        fi
    done < "$temp_file"

    rm "$temp_file"

    # 如果没有安装速装emby，引导安装
    if [ "$emby_installed" = false ]; then
        WARN "您未安装老G速装小雅emby，是否立即安装？（Y/N）  " && read -r -n 1 get_emby_install
        case $get_emby_install in
        [Yy]*)
            user_emby_fast
            exit 0
            ;;
        *) exit 0 ;;
        esac
    fi
    
    # 确认已安装emby后，获取默认安装路径
    default_media_dir=""
    if [ ${#emby_list[@]} -ne 0 ]; then
        # 获取第一个emby容器的媒体路径作为默认值
        entry=${emby_list[0]}
        container_name=$(echo "$entry" | cut -d':' -f1)
        host_path=$(echo "$entry" | cut -d':' -f2)
        if [ -n "$host_path" ]; then
            default_media_dir=$(dirname "$host_path")
        fi
    fi
    
    # 与用户交互获取媒体库安装目录
    if [ -n "$default_media_dir" ]; then
        read -erp "请输入老G看片资源安装目录（保持默认直接回车：$default_media_dir）：" media_dir
        media_dir=${media_dir:-$default_media_dir}
    else
        read -erp "请输入老G看片资源安装目录：" media_dir
    fi
    
    check_path $media_dir
    
    INFO "开始下载老G看片资源..."
    download_success=false
    for attempt in {1..3}; do
        INFO "第 ${attempt} 次尝试下载老G看片资源..."
        
        # 使用docker运行aria2c下载
        if docker run -i \
            --security-opt seccomp=unconfined \
            --rm \
            --net=host \
            -v "${media_dir}:/media" \
            -v "${GBOX_TMP}:/download" \
            --workdir=/download \
            -e LANG=C.UTF-8 \
            ailg/ggbond:latest \
            aria2c -o "老G看片.mp4" --continue=true -x6 --no-proxy="*" --conditional-get=true --allow-overwrite=true "${docker_address}/d/ailg_jf/115/emby/老G看片.mp4"; then
            
            local_size=$(du -b ${GBOX_TMP}/老G看片.mp4 | cut -f1)
            remote_size_check=$(curl -sL -r 0-0 -D - -o /dev/null --max-time 10 "${docker_address}/d/ailg_jf/115/emby/老G看片.mp4" | grep -i "Content-Range" | cut -d'/' -f2 | tr -d '\r')
            
            if [[ -f ${GBOX_TMP}/老G看片.mp4.aria2 ]] || [[ $remote_size_check -ne "$local_size" ]]; then
                WARN "第 ${attempt} 次下载老G看片资源不完整，将重新下载！"
                
                if [[ $attempt -eq 3 ]]; then
                    ERROR "三次尝试后老G看片资源依然下载不完整，请检查网络后重新运行脚本！"
                    exit 1
                fi
            else
                INFO "老G看片资源下载成功，开始解压..."
                download_success=true
                break
            fi
        else
            WARN "第 ${attempt} 次下载失败，将重新尝试！"
            
            if [[ $attempt -eq 3 ]]; then
                ERROR "三次尝试后下载都失败，请检查网络后重新运行脚本！"
                exit 1
            fi
        fi
    done
    
    if $download_success; then
        docker run -i \
            --security-opt seccomp=unconfined \
            --rm \
            --net=host \
            -v "${media_dir}:/media" \
            -v "${GBOX_TMP}:/download" \
            --workdir=/download \
            -e LANG=C.UTF-8 \
            ailg/ggbond:latest \
            bash -c "7z x -aoa -bb1 -mmt=16 /download/老G看片.mp4 -o/media/ && chmod -R 777 /media/老G看片"
        
        if [ $? -eq 0 ]; then
            INFO "${Green}老G看片资源安装成功！${NC}"
            INFO "资源文件已解压到${Blue}${media_dir}/老G看片${NC}目录"
            INFO "请在Emby中扫描老G看片目录完成入库，如没有相关媒体库，请自行添加，媒体库命名为老G电影或老G剧场，类型选电影或电视剧，挂载目录为${Blue}/ailg/老G看片/电影或/ailg/老G看片/电视剧${NC}"
            
            rm -f ${GBOX_TMP}/老G看片.mp4
            
            INFO "任务完成，返回主菜单..."
            return 0
        else
            ERROR "老G看片资源解压失败，请检查磁盘空间或重新运行脚本！"
        fi
    fi
}

emby_health_check_and_fix() {
    local target_container=""
    local check_only=0
    local auto_yes=0

    while [ $# -gt 0 ]; do
        case "$1" in
            --check|--dry-run)
                check_only=1
                ;;
            -y|--yes)
                auto_yes=1
                ;;
            *)
                if [ -z "$target_container" ]; then
                    target_container="$1"
                fi
                ;;
        esac
        shift
    done

    echo -e "—————————————————————————————————— \033[1;33mEmby 实例健康巡检与一键修复\033[0m ——————————————————————————————————"
    echo -e "\033[1;36m说明：本功能仅对当前 Emby 实例做实时探测，仅修复实际命中的问题，健康项自动跳过；所有修改均保留备份。\033[0m"
    echo -e ""

    local emby_name=""
    if [ -n "$target_container" ]; then
        if ! docker inspect "$target_container" >/dev/null 2>&1; then
            ERROR "未找到指定的 Emby 容器：${target_container}"
            return 1
        fi
        emby_name="$target_container"
    else
        local emby_entries=()
        local line
        while IFS= read -r line; do
            [ -n "$line" ] && emby_entries+=("$line")
        done < <(docker ps -a --format '{{.Names}}|{{.Image}}|{{.Status}}' 2>/dev/null | awk -F'|' 'tolower($2) ~ /embyserver|linuxserver\/emby/')

        if [ ${#emby_entries[@]} -eq 0 ]; then
            WARN "未自动探测到 Emby 容器。"
            read -erp "请手动输入要巡检的 Emby 容器名（按 b 返回）：" manual_name
            if [[ -z "$manual_name" || "$manual_name" =~ ^[BbQq]$ ]]; then
                return $GBOX_CANCEL_SIGNAL
            fi
            if ! docker inspect "$manual_name" >/dev/null 2>&1; then
                ERROR "未找到容器：${manual_name}"
                return 1
            fi
            emby_name="$manual_name"
        elif [ ${#emby_entries[@]} -eq 1 ]; then
            local c_name c_img c_stat
            IFS='|' read -r c_name c_img c_stat <<< "${emby_entries[0]}"
            INFO "探测到 Emby 容器：\033[1;33m${c_name}\033[0m  镜像：${c_img}  状态：${c_stat}"
            if [ "$auto_yes" -eq 1 ] || [ "$check_only" -eq 1 ]; then
                emby_name="$c_name"
            else
                read -erp "按回车确认巡检 [${c_name}]，或输入其他容器名（按 b 返回）：" user_input
                if [[ "$user_input" =~ ^[BbQq]$ ]]; then
                    return $GBOX_CANCEL_SIGNAL
                elif [ -n "$user_input" ]; then
                    if ! docker inspect "$user_input" >/dev/null 2>&1; then
                        ERROR "未找到容器：${user_input}"
                        return 1
                    fi
                    emby_name="$user_input"
                else
                    emby_name="$c_name"
                fi
            fi
        else
            echo -e "\033[1;37m探测到以下 Emby 容器，请选择要巡检的实例：\033[0m"
            local idx
            for idx in "${!emby_entries[@]}"; do
                local c_name c_img c_stat
                IFS='|' read -r c_name c_img c_stat <<< "${emby_entries[$idx]}"
                printf "[ %-1d ] 容器名: \033[1;33m%-20s\033[0m 镜像: %-32s 状态: %s\n" $((idx + 1)) "$c_name" "$c_img" "$c_stat"
            done
            echo -e "[ 0 ] \033[1;33m手动输入容器名\033[0m"
            echo -e "[ b ] \033[1;31m返回上级菜单\033[0m"

            while :; do
                read -erp "请输入序号：" sel
                if [[ "$sel" =~ ^[BbQq]$ ]]; then
                    return $GBOX_CANCEL_SIGNAL
                elif [ "$sel" = "0" ]; then
                    read -erp "请输入 Emby 容器名：" manual_name
                    if [ -n "$manual_name" ] && docker inspect "$manual_name" >/dev/null 2>&1; then
                        emby_name="$manual_name"
                        break
                    fi
                    ERROR "未找到容器：${manual_name}"
                elif [[ "$sel" =~ ^[0-9]+$ ]] && [ "$sel" -ge 1 ] && [ "$sel" -le ${#emby_entries[@]} ]; then
                    IFS='|' read -r emby_name _ _ <<< "${emby_entries[$((sel - 1))]}"
                    break
                else
                    ERROR "输入无效，请输入 0-${#emby_entries[@]} 或 b 返回。"
                fi
            done
        fi
    fi

    local emby_image_name
    emby_image_name=$(docker inspect -f '{{.Config.Image}}' "$emby_name" 2>/dev/null)
    local is_running
    is_running=$(docker inspect -f '{{.State.Running}}' "$emby_name" 2>/dev/null)

    if [ "$is_running" != "true" ]; then
        WARN "容器 ${emby_name} 当前未运行（速装版 Emby 需启动后才会挂载内部 /volume_cfg/config）。"
        if [ "$check_only" -eq 1 ]; then
            ERROR "只读探测模式下无法检查已停止的容器，请先启动容器 ${emby_name} 后重试。"
            return 1
        fi
        local start_ans="Y"
        if [ "$auto_yes" -ne 1 ]; then
            read -erp "是否先启动容器 ${emby_name} 以便实时巡检？(Y/n，默认Y)：" start_ans
            start_ans=${start_ans:-Y}
        fi
        if [[ ! "$start_ans" =~ ^[Yy]$ ]]; then
            INFO "已取消巡检。"
            return 0
        fi
        INFO "正在启动容器 ${emby_name}..."
        if ! docker start "$emby_name" >/dev/null 2>&1; then
            ERROR "启动容器 ${emby_name} 失败，请检查 docker logs ${emby_name}。"
            return 1
        fi
        local wait_i
        for wait_i in $(seq 1 15); do
            if docker exec "$emby_name" sh -c '[ -f /volume_cfg/config/config/system.xml ] || [ -f /config/config/system.xml ]' >/dev/null 2>&1; then
                break
            fi
            sleep 1
        done
    fi

    INFO "正在实时探测容器 ${emby_name} 内部状态..."
    local probe_out
    if ! probe_out=$(docker exec "$emby_name" sh -c '
        cfg_dir=""
        for d in /volume_cfg/config /config; do
            if [ -f "$d/config/system.xml" ]; then
                cfg_dir="$d"
                break
            fi
        done
        if [ -z "$cfg_dir" ]; then
            echo "EMBY_CFG_DIR="
            exit 0
        fi
        echo "EMBY_CFG_DIR=$cfg_dir"

        active_log=""
        if [ -f "$cfg_dir/logs/embyserver.txt" ]; then
            active_log="$cfg_dir/logs/embyserver.txt"
        else
            active_log=$(ls -t "$cfg_dir/logs"/embyserver*.txt 2>/dev/null | head -n 1)
        fi
        echo "ACTIVE_LOG=$active_log"

        emby_ver=""
        if [ -n "$active_log" ] && [ -f "$active_log" ]; then
            emby_ver=$(sed -n "s/.*[Vv]ersion: *\([0-9][0-9.]*\).*/\1/p" "$active_log" 2>/dev/null | head -n 1)
        fi
        echo "EMBY_VER=$emby_ver"

        recent_logs=$(ls -t "$cfg_dir/logs"/embyserver*.txt 2>/dev/null | head -n 2)

        coverart_exists=0
        coverart_err=0
        if [ -f "$cfg_dir/plugins/CoverArt.dll" ]; then
            coverart_exists=1
            for lf in $recent_logs; do
                [ -f "$lf" ] || continue
                c=$(grep -c "CoverArt is expired" "$lf" 2>/dev/null || true)
                c=${c:-0}
                coverart_err=$((coverart_err + c))
            done
        fi
        echo "COVERART_EXISTS=$coverart_exists"
        echo "COVERART_EXPIRED_CNT=$coverart_err"

        incompat_rollback=""
        incompat_nobuiltin=""
        for dll_path in "$cfg_dir/plugins"/*.dll; do
            [ -f "$dll_path" ] || continue
            dll_base=$(basename "$dll_path")
            if grep -qa "IHasSupportedExternalIdentifiers" "$dll_path" 2>/dev/null; then
                if [ -f "/system/plugins/$dll_base" ] && ! grep -qa "IHasSupportedExternalIdentifiers" "/system/plugins/$dll_base" 2>/dev/null; then
                    [ -n "$incompat_rollback" ] && incompat_rollback="${incompat_rollback},"
                    incompat_rollback="${incompat_rollback}${dll_base}"
                else
                    [ -n "$incompat_nobuiltin" ] && incompat_nobuiltin="${incompat_nobuiltin},"
                    incompat_nobuiltin="${incompat_nobuiltin}${dll_base}"
                fi
            fi
        done
        echo "INCOMPAT_ROLLBACK_DLLS=$incompat_rollback"
        echo "INCOMPAT_NOBUILTIN_DLLS=$incompat_nobuiltin"

        strm_assistant_exists=0
        strm_moviedb_fail=0
        if [ -f "$cfg_dir/plugins/StrmAssistant.dll" ]; then
            strm_assistant_exists=1
            if [ -n "$active_log" ] && [ -f "$active_log" ]; then
                strm_moviedb_fail=$(grep -cE "Strm Assistant: (MovieDb|ChineseMovieDb|AltMovieDbConfig) Init Failed" "$active_log" 2>/dev/null || true)
                strm_moviedb_fail=${strm_moviedb_fail:-0}
            fi
        fi
        echo "STRM_ASSISTANT_EXISTS=$strm_assistant_exists"
        echo "STRM_MOVIEDB_FAIL_CNT=$strm_moviedb_fail"

        sys_xml="$cfg_dir/config/system.xml"
        db_cache=$(sed -n "s/.*<DatabaseCacheSizeMB>\([0-9][0-9]*\)<\/DatabaseCacheSizeMB>.*/\1/p" "$sys_xml" 2>/dev/null | head -n 1)
        db_conn=$(sed -n "s/.*<MaxLibraryDbConnections>\([0-9][0-9]*\)<\/MaxLibraryDbConnections>.*/\1/p" "$sys_xml" 2>/dev/null | head -n 1)
        auto_update=$(sed -n "s/.*<EnableAutoUpdate>\([a-zA-Z]*\)<\/EnableAutoUpdate>.*/\1/p" "$sys_xml" 2>/dev/null | head -n 1)
        echo "DB_CACHE_MB=$db_cache"
        echo "DB_MAX_CONN=$db_conn"
        echo "ENABLE_AUTO_UPDATE=$auto_update"

        act_exists=0
        act_err=0
        if [ -f "$cfg_dir/data/activitylog.db" ]; then
            act_exists=1
            if [ -f "$cfg_dir/logs/embyserver.txt" ]; then
                act_err=$(grep -c "Error in CreateLogEntry" "$cfg_dir/logs/embyserver.txt" 2>/dev/null || true)
                act_err=${act_err:-0}
            fi
        fi
        echo "ACTIVITY_DB_EXISTS=$act_exists"
        echo "ACTIVITY_ERR_CNT=$act_err"
    ' 2>/dev/null); then
        ERROR "无法进入容器 ${emby_name} 执行探测，请检查容器状态与权限。"
        return 1
    fi

    local EMBY_CFG_DIR="" ACTIVE_LOG="" EMBY_VER=""
    local COVERART_EXISTS=0 COVERART_EXPIRED_CNT=0
    local INCOMPAT_ROLLBACK_DLLS="" INCOMPAT_NOBUILTIN_DLLS=""
    local STRM_ASSISTANT_EXISTS=0 STRM_MOVIEDB_FAIL_CNT=0
    local DB_CACHE_MB="" DB_MAX_CONN="" ENABLE_AUTO_UPDATE=""
    local ACTIVITY_DB_EXISTS=0 ACTIVITY_ERR_CNT=0

    local k v
    while IFS='=' read -r k v; do
        case "$k" in
            EMBY_CFG_DIR) EMBY_CFG_DIR="$v" ;;
            ACTIVE_LOG) ACTIVE_LOG="$v" ;;
            EMBY_VER) EMBY_VER="$v" ;;
            COVERART_EXISTS) COVERART_EXISTS="${v:-0}" ;;
            COVERART_EXPIRED_CNT) COVERART_EXPIRED_CNT="${v:-0}" ;;
            INCOMPAT_ROLLBACK_DLLS) INCOMPAT_ROLLBACK_DLLS="$v" ;;
            INCOMPAT_NOBUILTIN_DLLS) INCOMPAT_NOBUILTIN_DLLS="$v" ;;
            STRM_ASSISTANT_EXISTS) STRM_ASSISTANT_EXISTS="${v:-0}" ;;
            STRM_MOVIEDB_FAIL_CNT) STRM_MOVIEDB_FAIL_CNT="${v:-0}" ;;
            DB_CACHE_MB) DB_CACHE_MB="$v" ;;
            DB_MAX_CONN) DB_MAX_CONN="$v" ;;
            ENABLE_AUTO_UPDATE) ENABLE_AUTO_UPDATE="$v" ;;
            ACTIVITY_DB_EXISTS) ACTIVITY_DB_EXISTS="${v:-0}" ;;
            ACTIVITY_ERR_CNT) ACTIVITY_ERR_CNT="${v:-0}" ;;
        esac
    done <<< "$probe_out"

    if [ -z "$EMBY_CFG_DIR" ]; then
        ERROR "未在容器 ${emby_name} 中找到 config/system.xml（已探测 /volume_cfg/config 与 /config）。"
        return 1
    fi

    local fix_coverart=0 fix_incompat_plugins=0 fix_auto_update=0 fix_db_cache=0 fix_db_conn=0 fix_activity_db=0
    local fix_count=0

    [[ "$COVERART_EXISTS" == "1" && "$COVERART_EXPIRED_CNT" =~ ^[0-9]+$ && "$COVERART_EXPIRED_CNT" -gt 0 ]] && { fix_coverart=1; fix_count=$((fix_count + 1)); }
    [[ -n "$INCOMPAT_ROLLBACK_DLLS" ]] && { fix_incompat_plugins=1; fix_count=$((fix_count + 1)); }
    if [[ "$STRM_ASSISTANT_EXISTS" == "1" || "$fix_incompat_plugins" == "1" ]] && [[ "${ENABLE_AUTO_UPDATE,,}" == "true" ]]; then
        fix_auto_update=1
        fix_count=$((fix_count + 1))
    fi
    gbox_emby_db_targets
    # 只在"低于目标值"时上抬；已经高于目标的不动，避免把调优成果压回去
    [[ "$DB_CACHE_MB" =~ ^[0-9]+$ && "$DB_CACHE_MB" -lt "$GBOX_EMBY_DB_CACHE" ]] && fix_db_cache=1
    [[ "$DB_MAX_CONN" =~ ^[0-9]+$ && "$DB_MAX_CONN" -lt "$GBOX_EMBY_DB_CONN" ]] && fix_db_conn=1
    [[ "$fix_db_cache" == "1" || "$fix_db_conn" == "1" ]] && fix_count=$((fix_count + 1))
    [[ "$ACTIVITY_DB_EXISTS" == "1" && "$ACTIVITY_ERR_CNT" =~ ^[0-9]+$ && "$ACTIVITY_ERR_CNT" -gt 0 ]] && { fix_activity_db=1; fix_count=$((fix_count + 1)); }

    echo -e ""
    echo -e "———————————————————————————————————— \033[1;33m巡 检 报 告\033[0m ————————————————————————————————————"
    echo -e "容器名称：\033[1;33m${emby_name}\033[0m"
    echo -e "镜像版本：${emby_image_name}${EMBY_VER:+ (Emby ${EMBY_VER})}"
    echo -e "配置目录：${EMBY_CFG_DIR}"
    echo -e "日志路径：${ACTIVE_LOG:-未发现日志}"
    echo -e ""

    if [ "$fix_coverart" -eq 1 ]; then
        echo -e "[1/5] 过期插件 CoverArt.dll        : \033[1;31m[需修复]\033[0m 检测到过期报错（近期日志 ${COVERART_EXPIRED_CNT} 次），将移至 plugins_disabled/"
    elif [ "$COVERART_EXISTS" -eq 1 ]; then
        echo -e "[1/5] 过期插件 CoverArt.dll        : \033[1;32m[跳过]\033[0m 存在 CoverArt.dll，但近期日志未出现 expired 报错"
    else
        echo -e "[1/5] 过期插件 CoverArt.dll        : \033[1;32m[跳过]\033[0m 未安装或已移出"
    fi

    if [ "$fix_incompat_plugins" -eq 1 ]; then
        local strm_hint=""
        [ "$STRM_MOVIEDB_FAIL_CNT" -gt 0 ] && strm_hint="，已导致神医助手初始化失败 ${STRM_MOVIEDB_FAIL_CNT} 项"
        echo -e "[2/5] 高版本不兼容插件回滚         : \033[1;31m[需修复]\033[0m 检出不兼容高版本插件 [${INCOMPAT_ROLLBACK_DLLS}]${strm_hint}，将备份并回滚至镜像原配兼容版"
    elif [ -n "$INCOMPAT_NOBUILTIN_DLLS" ]; then
        echo -e "[2/5] 高版本不兼容插件回滚         : \033[1;33m[跳过]\033[0m 检出 [${INCOMPAT_NOBUILTIN_DLLS}] 不兼容，但 /system/plugins 无原配回退版（请手动处理）"
    else
        echo -e "[2/5] 高版本不兼容插件回滚         : \033[1;32m[跳过]\033[0m 所有插件与当前 Emby 版本兼容（无 IHasSupportedExternalIdentifiers 冲突）"
    fi

    if [ "$fix_auto_update" -eq 1 ]; then
        echo -e "[3/5] 自动更新防破坏保护           : \033[1;31m[需修复]\033[0m EnableAutoUpdate=true，将设为 false 防止 Emby 再次自动升坏 MovieDb 等原配插件导致神医助手失效"
    else
        echo -e "[3/5] 自动更新防破坏保护           : \033[1;32m[跳过]\033[0m 当前自动更新状态安全（EnableAutoUpdate=${ENABLE_AUTO_UPDATE:-未配置}）"
    fi

    if [ "$fix_db_cache" -eq 1 ] || [ "$fix_db_conn" -eq 1 ]; then
        local db_msg=""
        [ "$fix_db_cache" -eq 1 ] && db_msg="DatabaseCacheSizeMB: ${DB_CACHE_MB} -> ${GBOX_EMBY_DB_CACHE}"
        if [ "$fix_db_conn" -eq 1 ]; then
            [ -n "$db_msg" ] && db_msg="${db_msg}, "
            db_msg="${db_msg}MaxLibraryDbConnections: ${DB_MAX_CONN} -> ${GBOX_EMBY_DB_CONN}"
        fi
        echo -e "[4/5] 数据库缓存配置 system.xml    : \033[1;31m[需修复]\033[0m ${db_msg}（低于本机推荐值，将上调）"
    else
        echo -e "[4/5] 数据库缓存配置 system.xml    : \033[1;32m[跳过]\033[0m 当前值正常（Cache=${DB_CACHE_MB:-未配置}MB, MaxConn=${DB_MAX_CONN:-未配置}，推荐 ${GBOX_EMBY_DB_CACHE}/${GBOX_EMBY_DB_CONN}）"
    fi

    if [ "$fix_activity_db" -eq 1 ]; then
        echo -e "[5/5] 活动日志库 activitylog.db    : \033[1;31m[需修复]\033[0m 当前日志检测到 Error in CreateLogEntry（${ACTIVITY_ERR_CNT} 次），将备份后由 Emby 重建"
    else
        echo -e "[5/5] 活动日志库 activitylog.db    : \033[1;32m[跳过]\033[0m 未检测到结构错配报错"
    fi
    echo -e "——————————————————————————————————————————————————————————————————————————————————"

    if [ "$fix_count" -eq 0 ]; then
        INFO "${Green}巡检完成：当前 Emby 实例未发现上述已知问题，无需修改或重启。${NC}"
        return 0
    fi

    if [ "$check_only" -eq 1 ]; then
        WARN "只读探测模式：发现 ${fix_count} 项可修复问题（未执行修改）。去掉 --check 参数运行即可一键修复。"
        return 0
    fi

    echo -e "\033[1;33m提示：所有被移出或修改的文件均会保留带时间戳的备份（位于 ${EMBY_CFG_DIR} 下），可随时手动还原。\033[0m"
    local confirm="Y"
    if [ "$auto_yes" -ne 1 ]; then
        read -erp "共检测到 ${fix_count} 项可修复问题，是否立即修复并重启容器 ${emby_name}？(Y/n，默认Y)：" confirm
        confirm=${confirm:-Y}
    fi
    if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
        INFO "已取消修复，未做任何修改。"
        return 0
    fi

    local ts
    ts=$(date +%Y%m%d_%H%M%S)
    INFO "正在执行修复（备份后缀：bak_${ts}）..."

    if ! docker exec "$emby_name" sh -c '
        cfg_dir="$1"
        ts="$2"
        f_coverart="$3"
        incompat_csv="$4"
        f_auto_update="$5"
        f_db_cache="$6"
        f_db_conn="$7"
        f_act_db="$8"
        tgt_cache="$9"
        tgt_conn="${10}"

        if [ "$f_coverart" = "1" ] && [ -f "$cfg_dir/plugins/CoverArt.dll" ]; then
            mkdir -p "$cfg_dir/plugins_disabled" || exit 1
            mv "$cfg_dir/plugins/CoverArt.dll" "$cfg_dir/plugins_disabled/CoverArt.dll.bak_${ts}" || exit 1
            echo "FIXED: CoverArt.dll -> plugins_disabled/CoverArt.dll.bak_${ts}"
        fi

        if [ -n "$incompat_csv" ]; then
            mkdir -p "$cfg_dir/plugins_disabled" || exit 1
            old_ifs="$IFS"
            IFS=","
            for dll_name in $incompat_csv; do
                [ -n "$dll_name" ] || continue
                if [ -f "$cfg_dir/plugins/$dll_name" ] && [ -f "/system/plugins/$dll_name" ]; then
                    mv "$cfg_dir/plugins/$dll_name" "$cfg_dir/plugins_disabled/${dll_name}.bak_${ts}" || exit 1
                    cp -p "/system/plugins/$dll_name" "$cfg_dir/plugins/$dll_name" || exit 1
                    echo "FIXED: ${dll_name} 已回滚至 /system/plugins/${dll_name}（旧版备份：plugins_disabled/${dll_name}.bak_${ts}）"
                fi
            done
            IFS="$old_ifs"
        fi

        if [ "$f_auto_update" = "1" ] || [ "$f_db_cache" = "1" ] || [ "$f_db_conn" = "1" ]; then
            sys_xml="$cfg_dir/config/system.xml"
            cp -p "$sys_xml" "${sys_xml}.bak_${ts}" || exit 1
            cp "$sys_xml" "${sys_xml}.tmp_${ts}" || exit 1
            if [ "$f_auto_update" = "1" ]; then
                sed "s|<EnableAutoUpdate>[Tt][Rr][Uu][Ee]</EnableAutoUpdate>|<EnableAutoUpdate>false</EnableAutoUpdate>|" "${sys_xml}.tmp_${ts}" > "${sys_xml}.tmp2_${ts}" && mv "${sys_xml}.tmp2_${ts}" "${sys_xml}.tmp_${ts}"
            fi
            if [ "$f_db_cache" = "1" ]; then
                sed "s|<DatabaseCacheSizeMB>[0-9][0-9]*</DatabaseCacheSizeMB>|<DatabaseCacheSizeMB>${tgt_cache}</DatabaseCacheSizeMB>|" "${sys_xml}.tmp_${ts}" > "${sys_xml}.tmp2_${ts}" && mv "${sys_xml}.tmp2_${ts}" "${sys_xml}.tmp_${ts}"
            fi
            if [ "$f_db_conn" = "1" ]; then
                sed "s|<MaxLibraryDbConnections>[0-9][0-9]*</MaxLibraryDbConnections>|<MaxLibraryDbConnections>${tgt_conn}</MaxLibraryDbConnections>|" "${sys_xml}.tmp_${ts}" > "${sys_xml}.tmp2_${ts}" && mv "${sys_xml}.tmp2_${ts}" "${sys_xml}.tmp_${ts}"
            fi
            if [ -s "${sys_xml}.tmp_${ts}" ]; then
                cat "${sys_xml}.tmp_${ts}" > "$sys_xml"
                rm -f "${sys_xml}.tmp_${ts}" "${sys_xml}.tmp2_${ts}"
                echo "FIXED: system.xml updated (backup: system.xml.bak_${ts})"
            else
                rm -f "${sys_xml}.tmp_${ts}" "${sys_xml}.tmp2_${ts}"
                exit 1
            fi
        fi

        if [ "$f_act_db" = "1" ] && [ -f "$cfg_dir/data/activitylog.db" ]; then
            mv "$cfg_dir/data/activitylog.db" "$cfg_dir/data/activitylog.db.bak_${ts}" || exit 1
            [ -f "$cfg_dir/data/activitylog.db-wal" ] && mv "$cfg_dir/data/activitylog.db-wal" "$cfg_dir/data/activitylog.db-wal.bak_${ts}"
            [ -f "$cfg_dir/data/activitylog.db-shm" ] && mv "$cfg_dir/data/activitylog.db-shm" "$cfg_dir/data/activitylog.db-shm.bak_${ts}"
            echo "FIXED: activitylog.db -> activitylog.db.bak_${ts}"
        fi
    ' _ "$EMBY_CFG_DIR" "$ts" "$fix_coverart" "$INCOMPAT_ROLLBACK_DLLS" "$fix_auto_update" "$fix_db_cache" "$fix_db_conn" "$fix_activity_db" "$GBOX_EMBY_DB_CACHE" "$GBOX_EMBY_DB_CONN"; then
        ERROR "容器内修复命令执行失败，请检查容器权限或磁盘空间。"
        return 1
    fi

    INFO "正在重启容器 ${emby_name} 使修改生效..."
    if ! docker restart "$emby_name" >/dev/null 2>&1; then
        ERROR "重启容器 ${emby_name} 失败，请手动执行 docker restart ${emby_name}。"
        return 1
    fi

    local wait_j
    for wait_j in $(seq 1 15); do
        if docker exec "$emby_name" sh -c '[ -f "$1/config/system.xml" ]' _ "$EMBY_CFG_DIR" >/dev/null 2>&1; then
            break
        fi
        sleep 1
    done
    sleep 3

    local verify_out
    verify_out=$(docker exec "$emby_name" sh -c '
        cfg_dir="$1"
        sys_xml="$cfg_dir/config/system.xml"
        c=$(sed -n "s/.*<DatabaseCacheSizeMB>\([0-9][0-9]*\)<\/DatabaseCacheSizeMB>.*/\1/p" "$sys_xml" 2>/dev/null | head -n 1)
        m=$(sed -n "s/.*<MaxLibraryDbConnections>\([0-9][0-9]*\)<\/MaxLibraryDbConnections>.*/\1/p" "$sys_xml" 2>/dev/null | head -n 1)
        au=$(sed -n "s/.*<EnableAutoUpdate>\([a-zA-Z]*\)<\/EnableAutoUpdate>.*/\1/p" "$sys_xml" 2>/dev/null | head -n 1)
        ca="已移出"; [ -f "$cfg_dir/plugins/CoverArt.dll" ] && ca="仍存在"
        bad_cnt=0
        for f in "$cfg_dir/plugins"/*.dll; do
            [ -f "$f" ] || continue
            grep -qa "IHasSupportedExternalIdentifiers" "$f" 2>/dev/null && bad_cnt=$((bad_cnt + 1))
        done
        incompat_str="无(全部兼容)"; [ "$bad_cnt" -gt 0 ] && incompat_str="仍残留${bad_cnt}个"
        echo "DatabaseCacheSizeMB=${c:-未配置}, MaxLibraryDbConnections=${m:-未配置}, EnableAutoUpdate=${au:-未配置}, CoverArt.dll=${ca}, 不兼容插件=${incompat_str}"
    ' _ "$EMBY_CFG_DIR" 2>/dev/null)

    INFO "${Green}Emby 实例 ${emby_name} 修复并重启完成！${NC}"
    [ -n "$verify_out" ] && INFO "重启后复核状态：${verify_out}"
    if [ "$fix_auto_update" -eq 1 ]; then
        INFO "提示：已关闭系统自动更新；如需更彻底防止定时任务升级插件，也可在 Emby 后台「计划任务 → 检查插件更新」中删除触发器。"
    fi
    INFO "如需回滚，备份文件位于容器内 ${EMBY_CFG_DIR}/plugins_disabled/、${EMBY_CFG_DIR}/config/system.xml.bak_${ts} 或 ${EMBY_CFG_DIR}/data/activitylog.db.bak_${ts}。"
    return 0
}

# ══════════════════════════════════════════════════════════════════════
# Emby 建议优化（勾选式）
#
# 这 6 项都能手改 system.xml，但"改成多少、为什么改"没有参照。
# 这里把建议值、当前值、判断依据摆在同一屏，勾选后一次写入、备份、重启。
# 判定标准写在 _et_ok 里：达到建议值即算已优化，不再重复写。
# ══════════════════════════════════════════════════════════════════════
# ══════════════════════════════════════════════════════════════════════
# Emby 数据库参数目标值（巡检与优化共用）
#
# 以前巡检把 DatabaseCacheSizeMB 硬压到 256、MaxLibraryDbConnections 压到 12，
# 那是给小内存盒子兜底的做法；优化模块又想往上调，两边各写各的数会互相拆台。
# 现在只在这里算一次：巡检"低于目标才上抬"，优化"一步写到目标值"。
#
# 缓存：按物理内存分档，约每 1G 内存给 64M，上限 1024（再高边际收益很小）。
# 连接数：每核 6 个，再按每 G 内存 3 个封顶，取小值并钳在 12~48。
# ══════════════════════════════════════════════════════════════════════
GBOX_EMBY_DB_CACHE=""
GBOX_EMBY_DB_CONN=""

gbox_emby_db_targets() {
    [ -n "$GBOX_EMBY_DB_CACHE" ] && [ -n "$GBOX_EMBY_DB_CONN" ] && return 0

    local mem_mb cores by_cpu by_mem
    mem_mb=$(awk '/MemTotal/{print int($2/1024)}' /proc/meminfo 2>/dev/null)
    mem_mb=${mem_mb:-0}
    cores=$(nproc 2>/dev/null || echo 2)

    if   [ "$mem_mb" -ge 12288 ]; then GBOX_EMBY_DB_CACHE=1024
    elif [ "$mem_mb" -ge 6144 ];  then GBOX_EMBY_DB_CACHE=512
    elif [ "$mem_mb" -ge 3072 ];  then GBOX_EMBY_DB_CACHE=384
    else                               GBOX_EMBY_DB_CACHE=256
    fi

    # ── 可调处（就这两行）────────────────────────────────────────────
    # 嫌小要更大胆：把 6 改成 8、3 改成 4，上限同步放到 64；
    # 嫌激进要更保守：改回 4 和 2，上限收到 32。其余逻辑不用动。
    # 连接数：每核 6 个，再按每 G 内存 3 个封顶，取小值并钳在 12~48。
    # 取 6 不取 8：Emby 的库查询多为短读，连接池经验是每核 4~6 条即可覆盖并发，
    # 再往上只是增加 SQLite 的锁竞争（页缓存每连接一份）。4 核 24 是推荐值。
    by_cpu=$((cores * 6))
    by_mem=$((mem_mb / 1024 * 3))
    [ "$by_cpu" -lt 12 ] && by_cpu=12
    [ "$by_cpu" -gt 48 ] && by_cpu=48
    [ "$by_mem" -lt 12 ] && by_mem=12
    [ "$by_mem" -gt 48 ] && by_mem=48
    GBOX_EMBY_DB_CONN=$by_cpu
    [ "$by_mem" -lt "$by_cpu" ] && GBOX_EMBY_DB_CONN=$by_mem

    return 0
}

_et_ok() {
    local k="$1" v="$2" lv
    lv=$(printf '%s' "$v" | tr 'A-Z' 'a-z')
    gbox_emby_db_targets
    case "$k" in
        DatabaseCacheSizeMB)
            [[ "$v" =~ ^[0-9]+$ ]] && [ "$v" -ge "$GBOX_EMBY_DB_CACHE" ] ;;
        MaxLibraryDbConnections)
            [[ "$v" =~ ^[0-9]+$ ]] && [ "$v" -ge "$GBOX_EMBY_DB_CONN" ] ;;
        LibraryMonitorDelaySeconds)
            [[ "$v" =~ ^[0-9]+$ ]] && [ "$v" -ge 300 ] ;;
        EnableSqLiteMmio)
            [ "$lv" = "true" ] ;;
        ProxyHeaderMode)
            # 4.9 默认 RemoteAddressesOnly；同机反代时 socket IP 是 127.0.0.1，
            # 这个默认值会直接丢弃 X-Forwarded-For
            [ "$lv" = "alladdresses" ] ;;
        VacuumDatabaseOnStartup)
            [ "$lv" = "false" ] ;;
        CoverArt)
            [ "$v" != "expired" ] ;;
        *)
            return 1 ;;
    esac
}

# 布尔值转人话，给勾选界面显示用
_et_disp() {
    case "$1" in
        true|True|TRUE)   echo "开" ;;
        false|False|FALSE) echo "关" ;;
        gone)             echo "移出" ;;
        expired)          echo "过期" ;;
        absent)           echo "未安装" ;;
        ok)               echo "在用" ;;
        AllAddresses)     echo "全部地址" ;;
        RemoteAddressesOnly) echo "仅远程地址" ;;
        LanAddressesOnly) echo "仅局域网地址" ;;
        None)             echo "不信任代理头" ;;
        "")               echo "未配置" ;;
        *)                echo "$1" ;;
    esac
}

emby_tune_49() {
    local emby_name="emby"

    if ! docker ps -a --format '{{.Names}}' 2>/dev/null | grep -qx "$emby_name"; then
        ERROR "未找到名为 ${emby_name} 的容器，请先完成 Emby 速装。"
        return 1
    fi
    if ! docker ps --format '{{.Names}}' 2>/dev/null | grep -qx "$emby_name"; then
        ERROR "容器 ${emby_name} 当前未运行，请先启动后再优化。"
        return 1
    fi

    local cfg_dir
    cfg_dir=$(docker exec "$emby_name" sh -c 'for d in /volume_cfg/config /config; do if [ -f "$d/config/system.xml" ]; then echo "$d"; break; fi; done' 2>/dev/null)
    if [ -z "$cfg_dir" ]; then
        ERROR "未在容器 ${emby_name} 中找到 config/system.xml（已探测 /volume_cfg/config 与 /config）。"
        return 1
    fi

    # Emby 4.10 移除了 MaxLibraryDbConnections。这里读一次真实版本：
    # 4.10+ 就把这一项标成「不适用」直接跳过，不再让用户勾了却发现写了个 Emby 不认识的字段。
    # 版本从启动日志首行取（Emby Server Version: 4.9.0.38），取不到按 4.9 处理。
    local emby_ver=""
    emby_ver=$(docker exec "$emby_name" sh -c '
        for f in "$1"/log/embyserver.txt /config/log/embyserver.txt; do
            [ -f "$f" ] || continue
            # 日志里是 "Emby Server Version: 4.9.0.38"；优先精确匹配，
            # 匹配不到再退回任意 "Version: x.y.z"（老版本日志格式略有差异）
            v=$(grep -m1 -oE "Emby Server Version: [0-9]+(\.[0-9]+)+" "$f" 2>/dev/null | head -n1)
            [ -z "$v" ] && v=$(grep -m1 -oE "Version: [0-9]+(\.[0-9]+)+" "$f" 2>/dev/null | head -n1)
            printf "%s" "$v" | sed "s/.*Version: //"
            break
        done' _ "$cfg_dir" 2>/dev/null | tr -d "\r")
    local db_conn_na=0
    case "$emby_ver" in
        4.1[0-9].*|4.[2-9][0-9].*|[5-9].*|[1-9][0-9].*) db_conn_na=1 ;;   # 4.10 及以上
    esac

    gbox_emby_db_targets
    local mem_mb cores
    mem_mb=$(awk '/MemTotal/{print int($2/1024)}' /proc/meminfo 2>/dev/null)
    cores=$(nproc 2>/dev/null || echo "?")

    # 字段名以 Emby 4.9 的 ServerConfiguration 为准，逐个在真实 system.xml 里核对过：
    #  - 不存在 VacuumDatabaseOnShutdown，Emby 只在启动时 VACUUM，字段是 VacuumDatabaseOnStartup
    #  - 客户端 IP 的真开关是 ProxyHeaderMode（枚举），IsBehindProxy 只影响 RequireHttps 的重定向判断
    #  - MaxLibraryDbConnections 在 Emby 4.10 已被移除，本项仅对 4.9 生效
    local -a keys=(DatabaseCacheSizeMB MaxLibraryDbConnections EnableSqLiteMmio ProxyHeaderMode LibraryMonitorDelaySeconds VacuumDatabaseOnStartup)
    local -a want=("$GBOX_EMBY_DB_CACHE" "$GBOX_EMBY_DB_CONN" true AllAddresses 300 false gone)
    local -a label=(
        "数据库缓存        "
        "库连接数          "
        "SQLite 内存映射   "
        "反代客户端识别    "
        "库监控延迟        "
        "启动全量整理      "
        "CoverArt 过期插件 "
    )
    # 单位，和 keys/want 一一对应
    local -a unit=(" MB" " 条" "" "" " 秒" "" "")
    # 每一项下方的一行说明，跟 label 一一对应
    local -a desc=(
        "库比缓存大得多时反复回盘，列表每滚一屏都要读一次盘（4.10 仍有效）"
        "媒体库多、并发查询会排队，加连接就是加并发窗口（仅 4.9，4.10 已移除该字段）"
        "NVMe 阵列上 mmap 比普通 read 少一次拷贝，库大时收益明显"
        "同机反代时默认值会丢掉 X-Forwarded-For，外网客户端全被认成同一个 IP"
        "爬虫正往同一个 img 写图，监控太灵敏会反复触发库刷新"
        "Emby 只在启动时做 VACUUM，库越大启动越慢，重启后第一次播放要等"
        "过期插件每个图片请求都报一次错，日志刷到上千条，出图自然慢"
    )

    local -a cur=()
    local k v
    for k in "${keys[@]}"; do
        v=$(docker exec "$emby_name" sh -c 'sed -n "s|.*<$1>\(.*\)</$1>.*|\1|p" "$2/config/system.xml" | head -n 1' _ "$k" "$cfg_dir" 2>/dev/null)
        cur+=("$v")
    done

    # 第 7 项 CoverArt 不是 system.xml 字段，单独探：dll 在不在、日志有没有过期报错
    local ca_state ca_cnt
    ca_cnt=$(docker exec "$emby_name" sh -c '
        cfg="$1"
        [ -f "$cfg/plugins/CoverArt.dll" ] || { echo "absent 0"; exit 0; }
        n=0
        [ -f "$cfg/logs/embyserver.txt" ] && n=$(grep -c "CoverArt is expired" "$cfg/logs/embyserver.txt" 2>/dev/null || true)
        n=${n:-0}
        if [ "$n" -gt 0 ]; then echo "expired $n"; else echo "ok 0"; fi
    ' _ "$cfg_dir" 2>/dev/null)
    ca_state="${ca_cnt%% *}"
    ca_cnt="${ca_cnt##* }"
    [ -z "$ca_state" ] && ca_state="absent"
    cur+=("$ca_state")

    # 当前 Emby 版本已移除的字段：既不该被勾选，也不该出现在「未达标」里
    _et_na() { [ "$1" = "1" ] && [ "$db_conn_na" = "1" ]; }
    _et_ok_i() {
        _et_na "$1" && return 0
        if [ "$1" = "6" ]; then
            _et_ok CoverArt "${cur[6]}"
        else
            _et_ok "${keys[$1]}" "${cur[$1]}"
        fi
    }
    local -a sel=(0 0 0 0 0 0 0)
    local i
    for i in 0 1 2 3 4 5 6; do
        _et_ok_i "$i" || sel[$i]=1
    done

    local ans n sc sc_def sc_all d def_on all_on bad choice
    local -a CHOICES=()
    # 界面照 share_resources.sh 勾选 pikpak/115/夸克 那套来：
    # "N) [✓] 描述"、逗号分隔可一次切多个、0 确认
    while :; do
        clear
        echo "请选择您要优化的 Emby 参数："
        echo "-------------------------------"
        for i in 0 1 2 3 4 5 6; do
            sc=" "
            [ "${sel[$i]}" = "1" ] && sc="✓"
            n=$((i + 1))
            if [ "$i" = "6" ] && [ "$ca_state" = "expired" ]; then
                curdisp="过期 ${ca_cnt} 次"
            else
                curdisp="$(_et_disp "${cur[$i]}")${unit[$i]}"
            fi
            if _et_na "$i"; then
                printf "\033[90m%d) [ ] %s   (Emby %s 已移除该字段，自动跳过)\033[0m\n" \
                    "$n" "${label[$i]}" "$emby_ver"
            elif _et_ok_i "$i"; then
                printf "\033[90m%d) [%s] %s%s   (已达标)\033[0m\n" \
                    "$n" "$sc" "${label[$i]}" "$curdisp"
            else
                printf "\033[32m%d) [%s] %s%s -> %s\033[0m\n" \
                    "$n" "$sc" "${label[$i]}" "$curdisp" "$(_et_disp "${want[$i]}")${unit[$i]}"
            fi
            printf "\033[2m      %s\033[0m\n" "${desc[$i]}"
        done
        def_on=1
        for i in 0 1 2 3 4 5 6; do
            d=0
            _et_ok_i "$i" || d=1
            [ "${sel[$i]}" = "$d" ] || def_on=0
        done
        all_on=1
        for i in 0 1 2 3 4 5 6; do [ "${sel[$i]}" = "1" ] || all_on=0; done
        sc_def=" "; sc_all=" "
        [ "$def_on" = "1" ] && sc_def="✓"
        [ "$all_on" = "1" ] && sc_all="✓"
        printf "\033[32m8) [%s] 默认（只勾未达标的项）\033[0m\n" "$sc_def"
        printf "\033[32m9) [%s] 全选\033[0m\n" "$sc_all"
        echo -e "\033[32m0) 确认并重启 Emby\033[0m"
        echo "-------------------------------"
        echo -e "\033[33m提示: 输入数字(如1,2,3)切换选中状态，输入0确认并继续，q 取消\033[0m"
        echo -e "\033[2m(容器 ${emby_name} · Emby ${emby_ver:-版本未识别} · ${mem_mb}MB / ${cores} 核 · 建议缓存 ${GBOX_EMBY_DB_CACHE}MB、连接 ${GBOX_EMBY_DB_CONN} 条)\033[0m"
        read -rp "请输入: " ans || { clear; return $GBOX_CANCEL_SIGNAL; }

        case "$ans" in
            [Qq]) clear; return $GBOX_CANCEL_SIGNAL ;;
            0) break ;;
        esac

        IFS=',' read -ra CHOICES <<< "$ans"
        bad=0
        for choice in "${CHOICES[@]}"; do
            choice=$(printf '%s' "$choice" | tr -d ' ')
            [ -z "$choice" ] && continue
            if [[ ! "$choice" =~ ^[0-9]+$ ]]; then
                ERROR "无效输入: '$choice'，请输入数字。"
                bad=1
                continue
            fi
            case "$choice" in
                1|2|3|4|5|6|7)
                    i=$((choice - 1))
                    if _et_na "$i"; then
                        WARN "第 ${choice} 项在当前 Emby ${emby_ver} 已移除，跳过。"
                        bad=1
                    elif _et_ok_i "$i"; then
                        WARN "第 ${choice} 项已达标（当前 $(_et_disp "${cur[$i]}")），无需再改。"
                        bad=1
                    else
                        [ "${sel[$i]}" = "1" ] && sel[$i]=0 || sel[$i]=1
                    fi
                    ;;
                8)
                    for i in 0 1 2 3 4 5 6; do
                        if _et_ok_i "$i"; then sel[$i]=0; else sel[$i]=1; fi
                    done
                    ;;
                9)
                    sel=(1 1 1 1 1 1 1)
                    _et_na 1 && sel[1]=0    # 已移除的字段不参与全选
                    ;;
                *)
                    ERROR "序号 ${choice} 不存在，请输入 1-9。"
                    bad=1
                    ;;
            esac
        done
        if [ "$bad" = "1" ]; then sleep 1.2; fi
    done

    local n_sel=0
    for i in 0 1 2 3 4 5 6; do
        [ "${sel[$i]}" = "1" ] && n_sel=$((n_sel + 1))
    done
    if [ "$n_sel" -eq 0 ]; then
        WARN "没有勾选任何项目，未做修改。"
        return 0
    fi

    local -a args=()
    local do_coverart=0
    for i in 0 1 2 3 4 5 6; do
        [ "${sel[$i]}" = "1" ] || continue
        # 兜底：NA 项即使被外部状态置 1 也不写入，避免往 4.10 的 system.xml 里塞废弃字段
        _et_na "$i" && continue
        if [ "$i" = "6" ]; then
            do_coverart=1
            continue
        fi
        if [ -z "${cur[$i]}" ]; then
            INFO "${keys[$i]} 在当前 system.xml 里还没有，将插入到 ServerConfiguration 末尾。"
        fi
        args+=("${keys[$i]}" "${want[$i]}")
    done
    if [ "${#args[@]}" -eq 0 ] && [ "$do_coverart" = "0" ]; then
        ERROR "勾选项都没有对应字段，未做修改。"
        return 1
    fi
    n_sel=$((${#args[@]} / 2 + do_coverart))

    local ts
    ts=$(date +%Y%m%d_%H%M%S)

    # 只吞 stderr：整段 >/dev/null 会把 get_config_path 里的交互提示也吞掉，用户会以为卡住
    [ -z "${config_dir}" ] && get_config_path 2>/dev/null
    if [ "${#args[@]}" -gt 0 ] && [ -n "${config_dir}" ] && [ -d "${config_dir}" ]; then
        if docker cp "${emby_name}:${cfg_dir}/config/system.xml" "${config_dir}/system.xml.bak_${ts}" >/dev/null 2>&1; then
            INFO "已在宿主留档：${config_dir}/system.xml.bak_${ts}"
        fi
    fi

    if [ "${#args[@]}" -gt 0 ]; then
    INFO "正在写入 $((${#args[@]} / 2)) 项配置..."
    if ! docker exec "$emby_name" sh -c '
        cfg="$1"; ts="$2"; shift 2
        sys="$cfg/config/system.xml"
        cp -p "$sys" "${sys}.bak_${ts}" || exit 1
        tmp="${sys}.tune_${ts}"
        cp "$sys" "$tmp" || exit 1
        while [ $# -ge 2 ]; do
            k="$1"; v="$2"; shift 2
            if grep -q "<${k}>" "$tmp"; then
                sed "s|<${k}>[^<]*</${k}>|<${k}>${v}</${k}>|" "$tmp" > "${tmp}.n" || exit 1
            else
                # 字段不存在（系统里没落盘过）：插到 </ServerConfiguration> 前。
                # 原来只做替换，标签不存在时 sed 静默返回 0，界面却报"写入成功"但值没变
                sed "s|</ServerConfiguration>|<${k}>${v}</${k}></ServerConfiguration>|" "$tmp" > "${tmp}.n" || exit 1
                grep -q "<${k}>" "${tmp}.n" || exit 1
            fi
            mv "${tmp}.n" "$tmp" || exit 1
        done
        cat "$tmp" > "$sys" || exit 1
        rm -f "$tmp" "${tmp}.n"
        echo WRITE_OK
    ' _ "$cfg_dir" "$ts" "${args[@]}" >/dev/null 2>&1; then
        ERROR "写入 system.xml 失败，容器内已保留备份 ${cfg_dir}/config/system.xml.bak_${ts}。"
        return 1
    fi
    fi

    if [ "$do_coverart" = "1" ]; then
        INFO "正在移出失效的 CoverArt 插件..."
        if docker exec "$emby_name" sh -c '
            cfg="$1"; ts="$2"
            mkdir -p "$cfg/plugins_disabled" || exit 1
            mv "$cfg/plugins/CoverArt.dll" "$cfg/plugins_disabled/CoverArt.dll.bak_${ts}" || exit 1
            echo MOVED
        ' _ "$cfg_dir" "$ts" >/dev/null 2>&1; then
            INFO "CoverArt.dll 已移至 ${cfg_dir}/plugins_disabled/CoverArt.dll.bak_${ts}"
        else
            WARN "CoverArt.dll 移出失败，可能已被移走，已跳过。"
        fi
    fi

    INFO "正在重启 ${emby_name} 使配置生效..."
    if ! docker restart "$emby_name" >/dev/null 2>&1; then
        ERROR "重启容器失败，请手动执行：docker restart ${emby_name}"
        return 1
    fi

    # 原来只等 system.xml 存在（它本来就在，等于没等）+ sleep 5。
    # 大库 Emby 重启后要 30~90 秒才响应，用户此刻点播放只会觉得"改完还是很慢"。
    # 判定分两层：端口 listen 只说明 Kestrel 绑上了，库还没加载完照样回 503 或空响应，
    # 所以必须拿到真实的 HTTP 200。容器里没有 curl（sh: curl: not found），
    # 用 bash 的 /dev/tcp 手写一个 HTTP/1.0 请求读状态行；路径两种都试
    # （带 base url 的 /emby/System/Info/Public 和不带的）。
    _emby_http_ready() {
        docker exec "$emby_name" bash -c '
            for p in /emby/System/Info/Public /System/Info/Public; do
                exec 3<>/dev/tcp/127.0.0.1/8096 2>/dev/null || continue
                printf "GET %s HTTP/1.0\r\nHost: 127.0.0.1:8096\r\nConnection: close\r\n\r\n" "$p" >&3
                line=""
                read -t 3 -r -u 3 line
                exec 3<&- 3>&-
                case "$line" in *" 200 "*) exit 0 ;; esac
            done
            exit 1' >/dev/null 2>&1
    }
    local j ready=0 t_start=$SECONDS
    for j in $(seq 1 60); do
        if _emby_http_ready; then
            ready=1
            break
        fi
        sleep 2
    done
    if [ "$ready" = "1" ]; then
        INFO "Emby 已返回 HTTP 200（用时约 $((SECONDS - t_start)) 秒）"
    else
        WARN "Emby 120 秒内未返回 HTTP 200，可能还在加载媒体库，或 8096 端口被改过；稍后到 Emby 日志确认"
    fi

    echo -e ""
    echo -e "———————————————————— \033[1;33m执 行 结 果\033[0m ————————————————————"
    for i in 0 1 2 3 4 5 6; do
        [ "${sel[$i]}" = "1" ] || continue
        if [ "$i" = "6" ]; then
            v=$(docker exec "$emby_name" sh -c '[ -f "$1/plugins/CoverArt.dll" ] && echo yes || echo no' _ "$cfg_dir" 2>/dev/null)
            if [ "$v" = "no" ]; then
                echo -e " \033[1;32m√\033[0m CoverArt.dll 已移出 plugins_disabled"
            else
                echo -e " \033[1;31mx\033[0m CoverArt.dll 仍存在 plugins/"
            fi
            continue
        fi
        v=$(docker exec "$emby_name" sh -c 'sed -n "s|.*<$1>\(.*\)</$1>.*|\1|p" "$2/config/system.xml" | head -n 1' _ "${keys[$i]}" "$cfg_dir" 2>/dev/null)
        if [ "$v" = "${want[$i]}" ]; then
            echo -e " \033[1;32m√\033[0m ${label[$i]} \033[1;32m${v}\033[0m"
        else
            echo -e " \033[1;31mx\033[0m ${label[$i]} 期望 ${want[$i]}，实际 ${v:-未读到}"
        fi
    done
    echo -e "——————————————————————————————————————————————————————————————————————"
    INFO "回滚：容器内 ${cfg_dir}/config/system.xml.bak_${ts}"
    [ -n "${config_dir}" ] && [ -f "${config_dir}/system.xml.bak_${ts}" ] && INFO "      宿主 ${config_dir}/system.xml.bak_${ts}"
    INFO "这些参数改完必须重启 Emby 才生效，本次已自动重启完成。"
    return 0
}

logo() {
    cat << 'LOGO' | echo -e "$(cat -)"

\033[1;32m—————————————————————————————————— \033[1;31mA I \033[1;33m老 \033[1;36mG \033[1;32m———————————————————————————————————————\033[0m

       $$$$$$\          $$$$$$$\   $$$$$$\  $$\   $$\ 
      $$  __$$\         $$  __$$\ $$  __$$\ $$ |  $$ |
      $$ /  \__|        $$ |  $$ |$$ /  $$ |\$$\ $$  |
      $$ |$$$$\ $$$$$$\ $$$$$$$\ |$$ |  $$ | \$$$$  / 
      $$ |\_$$ |\______|$$  __$$\ $$ |  $$ | $$  $$<  
      $$ |  $$ |        $$ |  $$ |$$ |  $$ |$$  /\$$\ 
      \$$$$$$  |        $$$$$$$  | $$$$$$  |$$ /  $$ |
       \______/         \_______/  \______/ \__|  \__|

\033[1;32m———————————————————————————————————————————————————————————————————————————————————\033[0m
# Copyright (c) 2025 AI老G <\033[1;36mhttps://space.bilibili.com/252166818\033[0m>
#
# Fork 维护：TGszy <\033[1;36mhttps://github.com/tgszy/gbox-lite\033[0m>
#
# 本项目基于 AI老G 的 G-Box 安装脚本裁剪而来，不是重写，也不是替代品：
# 调度逻辑、镜像、资源全部沿用上游，本仓库只改动脚本本身。
#
# 精简范围：仅保留 Emby 相关功能（安装编排、镜像速装、镜像扩容、挂载维护），
# 已移除 Jellyfin、夸克分享、PikPak、sun-panel 等无关模块。
#
# 上游原作者不保证脚本适用每个人的环境，请勿用于商业用途；
# 喜欢上游脚本可以请原作者喝咖啡：\033[1;36mhttps://ailg.ggbond.org/3q.jpg\033[0m
LOGO
}

# ══════════════════════════════════════════════════════════════════════
# 功能模块统一出口（v0.1.13）
#
# 原来各功能跑完就 exit，直接把人踢出脚本，想再做一个操作就得从头跑一遍菜单。
# 现在功能模块统一放进子 shell 执行：模块内部任何 exit 都只结束这一次操作，
# 回到这里给出「回主菜单 / 退出脚本」的选择。
#
# 约定：模块用 exit 99 表示"用户明确要退出整个脚本"，其余退出码一律当正常结束。
# 另有 90 = "用户按 b 主动返回"，外层见到 90 直接回上级菜单，不再弹「按任意键返回」：
# 原来取消动作也 return 0，被当成"执行成功"，于是按完 b 还要看 5 秒倒计时，跟提示不符。
# ══════════════════════════════════════════════════════════════════════
GBOX_EXIT_SIGNAL=99
GBOX_CANCEL_SIGNAL=90

gbx_end_prompt() {
    local _where="${1:-主菜单}"
    local _t="${2-5}"
    local _a=""
    echo ""
    if [ "${_t}" -gt 0 ] 2>/dev/null; then
        # 成功路径：倒计时自动走，手快可以按一下提前
        if read -t "${_t}" -n 1 -rp "按任意键返回${_where}（${_t} 秒后自动返回）" _a; then
            echo ""
        else
            echo ""
            return 0
        fi
    else
        # 失败/需人确认：停住等人按键
        if ! read -n 1 -rp "按任意键返回${_where}" _a; then
            echo ""
            exit 0
        fi
        echo ""
    fi
    # 保留 q 作为快捷退出，但不写在提示里
    case "${_a}" in
        [Qq]) echo -e "${Blue}已退出脚本，再见。${NC}"; exit 0 ;;
    esac
    return 0
}

# 跑一个功能模块：子 shell 隔离，模块内的 exit 不会带走主流程
gbx_run_module() {
    local _fn="$1"
    local _t="${2-5}"
    local _rc=0
    ( "$_fn" ) || _rc=$?
    if [ "$_rc" -eq "$GBOX_EXIT_SIGNAL" ]; then
        echo -e "${Blue}已退出脚本，再见。${NC}"
        exit 0
    fi
    # 用户按 b 主动返回：立刻回菜单，不弹提示（他刚按的就是"返回"）
    [ "$_rc" -eq "$GBOX_CANCEL_SIGNAL" ] && return 0
    # 成功按设定秒数自动回，失败一律停住等人看
    [ "$_rc" -eq 0 ] || _t=0
    gbx_end_prompt "主菜单" "$_t"
}

# 子菜单里跑一个功能：成功 5 秒自动回本级菜单，失败停下来等人看
# 这样周边功能的 8 项都是"用完还在原地"，不用回主菜单绕一圈
gbx_sub() {
    local _fn="$1"
    shift
    local _rc=0
    "$_fn" "$@" || _rc=$?
    if [ "$_rc" -eq "$GBOX_EXIT_SIGNAL" ]; then
        exit "$GBOX_EXIT_SIGNAL"
    fi
    # 按 b 取消：不用再拦一道「按任意键返回」，直接回上级菜单
    [ "$_rc" -eq "$GBOX_CANCEL_SIGNAL" ] && return 0
    if [ "$_rc" -eq 0 ]; then
        gbx_end_prompt "周边功能菜单" 5
    else
        gbx_end_prompt "周边功能菜单" 0
    fi
}

# ===== fork patch 005（v0.1.14）：4567 面板一键配置 =====
# 为什么走 HTTP API 而不是改数据库：
# 面板运行时 atv.mv.db 被 Java 独占打开，外部写会锁冲突或损坏；
# 面板自己对配置的读写全都过 /api/settings，鉴权头是 X-ACCESS-TOKEN，
# 这条链路是面板前端 index-*.js 里的真实调用，脚本照抄即可，
# 完事 POST /api/settings/restart-gbox 重启让开关生效。
# 好处：不停容器、不改库文件、不需要在手机上去点网页表单。
gbox_panel_locate() {
    local d
    for d in "$(dirname "$0")" /etc/g-box /vol1/1000/xiaoya .; do
        [ -f "$d/gbox_panel.py" ] && { echo "$d/gbox_panel.py"; return 0; }
    done
    return 1
}

gbox_panel_config() {
    local py3 tool code i
    py3=$(command -v python3 2>/dev/null)
    if [ -z "$py3" ]; then
        ERROR "系统里没有 python3，面板配置功能需要它来拼 JSON"
        INFO "飞牛 fnOS 默认自带 python3，可用 which python3 确认"
        return 1
    fi
    tool=$(gbox_panel_locate) || {
        ERROR "找不到 gbox_panel.py"
        INFO "它应该和 xy_ailg.sh 放在同一目录，或 /etc/g-box/ 下"
        return 1
    }
    if ! docker ps --format '{{.Names}}' 2>/dev/null | grep -qx "g-box"; then
        ERROR "g-box 容器没在运行，请先安装/启动 G-Box"
        return 1
    fi

    INFO "等待 4567 面板就绪（最多 60 秒）……"
    for i in $(seq 1 30); do
        code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 2 \
               --noproxy '*' "http://127.0.0.1:4567/" 2>/dev/null)
        if [ -n "$code" ] && [ "$code" != "000" ]; then
            INFO "面板已响应（HTTP $code）"
            "$py3" "$tool" wizard
            return $?
        fi
        sleep 2
    done
    ERROR "4567 面板 60 秒内没有响应"
    INFO "先看容器日志：docker logs --tail 80 g-box"
    return 1
}

main_menu() {
    # 非交互式终端（管道、脚本调用）下菜单无法工作，直接退出，避免 EOF 后无限刷屏
    if [ ! -t 0 ] && [ -z "${GBOX_ALLOW_NONTTY:-}" ]; then
        echo -e "${ERROR} 当前不是交互式终端，无法显示菜单"
        echo -e "${INFO} 请通过 SSH 登录后在终端里直接运行本脚本"
        echo -e "${INFO} 若要在脚本中调用，请设置 GBOX_ALLOW_NONTTY=1 并使用子命令（如 bash xy_ailg.sh g-box）"
        exit 1
    fi
    local user_select=""
    while true; do
        clear
        st_gbox=$(setup_status "$(docker ps -a | grep -E 'ailg/g-box' | awk '{print $NF}' | head -n1)")
        st_emby=$(setup_status "$(docker ps -a --format '{{.Names}}' | grep -E '^emby$' | head -n1 | xargs -I {} sh -c 'docker inspect --format "{{ range .Mounts }}{{ println .Source .Destination }}{{ end }}" {} | grep -qE "/xiaoya$ /media\b|\.img /media\.img" && echo {}')")

        logo
        echo -e "————————————————————————————————— \033[1;33m安  装  状  态\033[0m ——————————————————————————————————"
        echo -e "\e[33m\n\
G-Box：${st_gbox}      \e[33m小雅Emby：${st_emby}\n\
\e[0m\n\
———————————————————————————————————— \033[1;33mA  I  老  G\033[0m ——————————————————————————————————\n\
\033[1;35m1、安装/重装 G-Box\033[0m\n\
\n\
\033[1;35m2、安装/重装 小雅Emby（老G速装版）\033[0m\n\
\n\
\033[1;35m3、一键配置 4567 面板（115ck / 功能开关 / 外网地址）\033[0m\n\
\n\
\033[1;35mX、卸载/扩容/挂载 等周边功能\033[0m\n\
———————————————————————————————————————————————————————————————————————————————————"

        read -erp "请输入您的选择（1-3、X或q退出）：" user_select
        case $user_select in
            1)     clear; gbx_run_module user_gbox ;;
            2)     clear; gbx_run_module user_emby_fast 5 ;;
            3)     clear; gbx_run_module gbox_panel_config ;;
            [Xx])  clear; gbx_run_module user_selecto ;;
            [Qq])  exit 0 ;;
            *)
                ERROR "输入错误，按任意键重新输入！"
                read -r -n 1
                ;;
        esac
    done
}


check_root
check_env

case $1 in
    "g-box")
        fuck_docker
        update_gbox
        ;;
    "update_data")
        update_data
        ;;
    "temp-gbox")
        fuck_docker
        # 不能写成 `[ -z "$2" ] && temp_gbox || temp_gbox $2`：
        # temp_gbox 返回非 0 时 || 分支会再拿空参数跑一遍，等于失败后重装第二次
        if [ -z "$2" ]; then
            temp_gbox
        else
            temp_gbox "$2"
        fi
        ;;
    "3player")
        add_player
        ;;
    "xy-sync")
        xy_emby_sync
        ;;
    "temp-lgkp")
        temp_lgkp
        ;;
    "emby-fix")
        shift
        emby_health_check_and_fix "$@"
        ;;
    *)
        fuck_docker
        main_menu
        ;;
esac
# EOF:xy_ailg.sh
