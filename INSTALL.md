# 一键脚本使用说明

本文覆盖 `install.sh` 的完整用法：从零装起、菜单怎么走、出问题怎么查。

---

## 一、先确认三件事

| 检查项 | 命令 | 要求 |
|---|---|---|
| root 权限 | `id -u` | 必须返回 `0`。脚本会强制检查，非 root 直接退出 |
| Docker | `docker ps` | 能正常输出表头。注意 NAS 上 `admin` 账号往往需要 `sudo docker ps`，直跑返回空会被误判为"没装 Docker" |
| loop 支持 | `losetup -f` | 要能返回一个空设备名（如 `/dev/loop0`）。速装版 Emby 依赖 loop 挂载 img |

系统方面，Debian 12 / Ubuntu / 群晖 DSM / 威联通 QNAP 都跑过；脚本里有对应分支。**不支持的架构会直接报错**：只认 `x86_64` / `aarch64` / `armv7l`。

磁盘空间：115 完整版镜像约 115 GB，Lite 版约 105 GB，配置镜像约 15 GB。装之前先 `df -h` 看一眼。

---

## 二、安装方式

### 方式 A：一行命令

国内网络用这条（带 GitHub 加速，推荐）：

```bash
bash -c "$(curl -fsSL https://ghfast.top/https://raw.githubusercontent.com/tgszy/gbox-lite/main/install.sh)"
```

能直连 GitHub 用这条（更干净，脚本会自动跳过加速配置）：

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/tgszy/gbox-lite/main/install.sh)"
```

仓库地址配在 `install.sh` 顶部的 `GH_OWNER` / `GH_REPO` / `GH_BRANCH` 三行（v0.1.20 位于第 46–48 行），当前已是 `tgszy/gbox-lite`，直接可用：

```bash
GH_OWNER="${GH_OWNER:-tgszy}"          # ← fork 到别的账号时改这行
GH_REPO="${GH_REPO:-gbox-lite}"
GH_BRANCH="${GH_BRANCH:-main}"
```

`install.sh` 启动后会先做一次网络探测（Docker Hub 与 GitHub 并行，通常 15–25 秒），再决定下载源：

1. 直连可用 → 直接下，不配置任何加速
2. 直连不通 → 依次实测 `ghfast.top` / `tvv.tw` / `github.tbedu.top`，命中即用
3. 加速站全挂 → 退回裸直连，并在下载失败后自动换下一个源

每个文件都有独立的换源重试，最终仍失败才会报错，并逐个提示是哪个文件没下来。

### 方式 B：解压即用

```bash
tar xzf gbox-lite.tar.gz
cd gbox-lite
sudo bash install.sh
```

`install.sh` 会检测同目录下有没有 `scripts/xy_ailg.sh` 等三个文件，有就跳过联网下载直接执行。这是离线或 GitHub 被墙时最稳的方式。

### 方式 C：直接跑主脚本

```bash
cd gbox-lite/scripts
sudo bash xy_ailg.sh
```

注意 `xy_ailg.sh` 用 `source "$(dirname "$0")/xy_utils.sh"` 加载同目录文件，**三个脚本不能拆开**。

---

## 三、交互流程

### 首次运行

会先打印 7 条说明（Docker 镜像代理相关），输入 `Y` 继续：

1. 自动测试 Docker 镜像源连通性（2~3 分钟，卡住就 Ctrl+C 换网络重试）
2. 检测国内/海外网络，选择 GitHub 加速站，结果记到配置目录的 `gh_proxy.txt`
3. 检测 loop 支持（会下载 1 MB 测试文件，有本地缓存后秒过）
4. 进入主菜单

### 主菜单

```
G-Box：已安装     小雅Emby：已安装

1、安装/重装 G-Box
2、安装/重装 小雅Emby（老G速装版）
X、卸载/扩容/挂载 等周边功能
```

输入 `q` 退出。

### 装 G-Box（第 1 项）

会依次问：配置目录（默认 `/etc/xiaoya`）、时区、端口。装完是：

| 端口 | 用途 | 默认账号 |
|---|---|---|
| 4567 | G-Box 管理面板 | `admin` / `admin` |
| 5678 | alist 服务 | `guest` / `guest_Api789` |
| 6908 | Emby | — |

装完后到 `http://<NAS_IP>:4567` 登录，在「账号-详情」里填阿里云盘 token（`mytoken.txt` / `myopentoken.txt`）。没填 token 之前刮不出任何资源。

### 装 Emby（第 2 项）

只有两个选择：

```
1、小雅EMBY老G速装 - 115完整版 - 4.9.0.38    # 含 PikPak 数据
2、小雅EMBY老G速装 - 115-Lite版 - 4.9.0.38   # 无 PikPak，适合无梯子
```

选完会下载镜像（完整版 115 GB，慢网要几小时）。下载完自动挂载、启容器、配 Emby。

### 周边功能（X 项，11 项）

1. **卸载全在这** — 容器 + 镜像 + 数据目录，会二次确认
2. **挂载/卸载老G速装版镜像** — 手动挂 img，可设为开机自启
3. **速装 emby 镜像扩容** — 往 img 里加空间
4. **修复 Docker 镜像无法拉取** — 手动配镜像代理
5. **Emby 添加第三方播放器** — 往容器 index 里塞 `externalPlayer.js`
6. **爬虫同步** — 小雅 Emby 数据同步（G-Box 专用）
7. **一键安装小雅 Emby 音乐资源** — 下载并解压 music.mp4
8. **img 镜像自定义重装元数据** — 重装 Emby 元数据
9. **屏蔽 Emby 6908 端口** — 防止 web 端自动跳转
10. **容器配置修改** — 基于 runlike 提取配置后改挂载/端口/环境变量，会重建容器
11. **Emby 健康巡检与一键修复** — 过期插件、数据库缓存、日志库

---

## 四、环境变量

| 变量 | 默认值 | 说明 |
|---|---|---|
| `AILG_BASE` | `https://ailg.ggbond.org` | 上游资源源。镜像、`mount_ailg`、`runlike`、`share_resources.sh`、`GB_version` 都从这里拉 |
| `GBOX_TMP` | `${TMPDIR:-/tmp}` | 运行时临时目录。**不能含空格**，会启动即报错 |
| `XY_INSTALL_BASE` | GitHub raw | `install.sh` 的脚本下载源 |
| `GH_OWNER` / `GH_REPO` / `GH_BRANCH` | `tgszy` / `gbox-lite` / `main` | 仓库位置，fork 后改这三项 |

正确写法（写在 `sudo` 后面，否则会被 sudo 清掉）：

```bash
sudo GBOX_TMP=/vol1/tmp AILG_BASE=https://your-mirror.example.com bash xy_ailg.sh
```

或者：

```bash
export GBOX_TMP=/vol1/tmp
sudo -E bash xy_ailg.sh
```

`GBOX_TMP` 的用处：`/tmp` 空间不够时（115 GB 镜像走的是数据目录，但音乐资源、临时 img 会落这里），或者你想同时跑两套互不干扰。

---

## 五、常见问题

**脚本卡在"正在测试 Docker 镜像源"**

加速站测速本身就要 2~3 分钟，个别源会超时。耐心等，或 Ctrl+C 退出，检查 DNS：

```bash
nslookup docker.io
```

**下载镜像失败**

先看是不是 Docker 镜像代理失效。走周边第 4 项，或手动编辑配置目录里的 `docker_mirrors.txt`（一行一个，越靠前优先级越高，只用前两个）。

**GitHub 文件拉不下来**

看配置目录里的 `gh_proxy.txt`，里面记着当前用的加速站。删掉它下次会重新测速：

```bash
sudo rm /etc/xiaoya/gh_proxy.txt
```

**loop 检测卡住或失败**

脚本会问"是否跳过 loop 环境检测继续安装（默认 Y）"。跳过能继续，但后面挂 img 大概率失败。真失败的话检查：

```bash
sudo losetup -f          # 有没有空闲 loop 设备
ls /dev/loop*            # 设备节点在不在
```

**报"请先配置 docker_address.txt 后重试"**

这是脚本唯一硬依赖的配置文件，由 G-Box 安装流程自动生成（内容形如 `http://192.168.0.111:5678`）。没装过 G-Box 就想装 Emby 会撞上这个。先装 G-Box。

**端口被占用**

4567 / 5678 / 6908 三个端口要空着。查占用：

```bash
sudo ss -tlnp | grep -E '4567|5678|6908'
```

**装完进不去 4567**

```bash
sudo docker ps | grep g-box       # 容器在不在
sudo docker logs --tail 50 g-box  # 启动日志
```

常见原因是 token 没填，或者 G-Box 容器内 alist 没起来。

---

## 六、卸载

走「周边 → 1、卸载全在这」，会列出容器、镜像、数据目录让你逐项确认。

手工清理则是：

```bash
sudo docker rm -f g-box emby alist-strm 2>/dev/null
sudo docker rmi ailg/g-box:hostmode 2>/dev/null
sudo rm -rf /vol1/1000/xiaoya /etc/xiaoya   # 数据目录，确认清楚再删
```

注意 `mount_ailg` 若设过开机自启，`/etc/rc.local`、`/etc/systemd/system/`、crontab 里可能留有痕迹，卸载流程会自动清，手工删则要自己查。

---

## 七、验证安装是否正常

```bash
# 容器全 Up
sudo docker ps --format '{{.Names}}\t{{.Status}}'

# 面板通
curl -sI http://127.0.0.1:4567 | head -1

# alist 通
curl -s http://127.0.0.1:5678/ping
```

正常的话 `g-box`、`emby`、`alist-strm`、`xy-emd` 都在 `Up` 状态。