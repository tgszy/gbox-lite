# gbox-lite

> 小雅全家桶（G-Box / 小雅 Emby）安装脚本的精简 fork 版。
> 保留完整安装能力，去掉 Jellyfin、夸克分享、PikPak、内置 sun-panel 等用不到的部分，并修补了几处会长时间卡死或静默失败的地方。

基于 [AI老G](https://space.bilibili.com/252166818) 的 G-Box 安装脚本裁剪而来，**不是重写，也不是替代品**：调度逻辑、镜像、资源全部沿用上游，本仓库只改脚本本身。

---

## 这个仓库改了什么

| 项目 | 原版 | gbox-lite |
|---|---|---|
| Jellyfin | 完整支持，含独立安装分支、镜像白名单、专属 API Key | **整体移除**，固定 Emby 单模式 |
| 夸克分享 / PikPak | 支持 | 移除（115 完整版仍含 PikPak 数据镜像） |
| 内置 sun-panel | 支持 | 移除，固定关闭 |
| 开心版 Emby | 周边菜单可切换 | 移除 |
| G-Box 自动更新 | 支持 | 移除（避免上游更新覆盖本地改动） |
| 旧版单 loop 重建 / 一键重装系统 | 支持 | 移除 |
| Emby 速装版本 | 4.8.10.0 / 4.9.0.38 多版本 | 只留 **4.9.0.38**，分「115 完整版」与「115 Lite 版」 |
| 周边菜单 | 12 项 | **11 项**（删掉「常用镜像下载」死代码） |
| 网络请求 | 多处无超时，慢网会静默卡死 | **全部加超时上限**；大文件按传输速率判定，不按总时长 |
| GitHub 加速 | `setup_gh_proxy` 是死代码，从未被调用 | **重写并接线**，且把整条网络准备前移到安装器：一次探测 → 配镜像源 → 定加速站 → 带进度下载 → 启动主程序 |
| 临时文件 | 硬编码 `/tmp`，多实例互踩 | 统一走 `GBOX_TMP`（默认仍是 `/tmp`），并给容器配置文件加 PID 后缀 |

脚本总行数从 8565 降到 7649（`install.sh` 从一条 curl 变成五步流程，主脚本和工具库因裁剪净减少约 900 行）。

---

## 功能一览

**主菜单**

1. 安装 / 重装 G-Box
2. 安装 / 重装 小雅 Emby（老G速装版）
   - 1、115 完整版 4.9.0.38
   - 2、115 Lite 版 4.9.0.38（无 PikPak 数据，适合无梯子环境）
3. 卸载 / 扩容 / 挂载 等周边功能（11 项）

**周边 11 项**

1. 卸载全在这
2. 挂载 / 卸载老G速装版镜像
3. 速装 Emby 镜像扩容
4. 修复 Docker 镜像无法拉取（可手动配置镜像代理）
5. Emby 添加第三方播放器（Docker 版）
6. 安装 / 配置小雅 Emby 爬虫同步（G-Box 专用版）
7. 一键安装小雅 Emby 音乐资源
8. img 镜像自定义重装小雅 Emby 元数据
9. 屏蔽 Emby 6908 端口（防止自动跳转）
10. 容器配置修改（挂载点 / 端口 / 环境变量）
11. Emby 实例健康巡检与一键修复

---

## 快速开始

### 方式一：一键安装（国内推荐，带 GitHub 加速）

```bash
bash -c "$(curl -fsSL https://ghfast.top/https://raw.githubusercontent.com/tgszy/gbox-lite/main/install.sh)"
```

这一条就是完整安装：进来先测网络、配好 Docker 镜像源和 GitHub 加速站，再下载三个脚本并启动主菜单。国内网络直接用它，不要用裸直连那条。

### 方式二：直连安装（海外或已有代理）

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/tgszy/gbox-lite/main/install.sh)"
```

能直连 GitHub 和 Docker Hub 时这条更干净，脚本检测到两项都通就会跳过全部加速配置。

> 仓库地址已配好在 `install.sh` 第 24–26 行（`GH_OWNER` / `GH_REPO` / `GH_BRANCH`），当前指向 `tgszy/gbox-lite`。fork 到别的账号改这三行即可。

### 运行起来会看到什么

```
第一步  检测本地网络      Docker Hub 与 GitHub 并行探测，带转轮和已用秒数
第二步  Docker 镜像源      Hub 不通时并行测 10 个源，前 2 名做真实拉取验证后写入
第三步  GitHub 加速站      直连不通时并行实测 ghfast.top / tvv.tw / github.tbedu.top，用最快的那个
第四步  下载三个脚本       逐文件显示 [已下载 / 总大小 百分比]
第五步  启动主程序        网络结论直接传进去，不再重复探测一遍
```

- 全程自动，不再反复问 `[Y/n]`。
- 检测结论会记忆到配置目录（`docker_mirrors.txt` / `gh_proxy.txt`），下次运行直接复用。
- 唯一需要手动干预的情况：脚本报「当前不是交互式终端」。那是因为你用管道或 `nohup` 跑的，需要 SSH 登录后直接执行。

### 方式三：解压即用（不联网下载脚本）

```bash
tar xzf gbox-lite.tar.gz
cd gbox-lite
sudo bash install.sh
```

`install.sh` 检测到同目录存在 `scripts/` 时会跳过下载，直接执行本地脚本。

### 方式四：只用主脚本

```bash
cd gbox-lite/scripts
sudo bash xy_ailg.sh
```

主脚本通过 `source "$(dirname "$0")/"` 加载同目录的 `xy_utils.sh`、`xy_sync.sh`，三个文件必须放在一起。单独跑主脚本时网络探测由它自己做，行为和原版一致。

详细步骤、交互说明、常见问题见 [INSTALL.md](INSTALL.md)。

---

## 目录结构

```
gbox-lite/
├── install.sh              # 一键入口：网络检测 → 加速配置 → 下载脚本 → 执行主脚本（含本地模式，668 行）
├── scripts/
│   ├── xy_ailg.sh          # 主脚本：菜单、安装编排、周边功能（3412 行）
│   ├── xy_utils.sh         # 工具库：环境检测、镜像加速、loop、代理（2991 行）
│   └── xy_sync.sh          # 小雅 Emby 数据同步（578 行）
├── INSTALL.md              # 一键脚本使用说明
├── CHANGELOG.md
├── LICENSE
└── README.md
```

---

## 环境变量

| 变量 | 默认值 | 作用 |
|---|---|---|
| `AILG_BASE` | `https://ailg.ggbond.org` | **上游资源基址**：镜像 img、`mount_ailg`、`runlike`、`share_resources.sh`、`GB_version` 全部从这里拉 |
| `GBOX_TMP` | `${TMPDIR:-/tmp}` | 脚本运行时临时目录。路径不能含空格 |
| `XY_INSTALL_BASE` | GitHub raw 地址 | `install.sh` 的脚本下载源，可指向自建反代 |
| `GH_OWNER` / `GH_REPO` / `GH_BRANCH` | `tgszy` / `gbox-lite` / `main` | 仓库位置，已对应本仓库，fork 后改这三项 |
| `GBOX_NO_ACCEL` | 空 | 设为 `1` 则跳过全部加速配置，强制直连 |
| `GBOX_ALLOW_NONTTY` | 空 | 设为 `1` 允许在非交互终端跑主菜单（配合 `bash xy_ailg.sh g-box` 这类子命令） |

示例：

```bash
# 用自建资源源 + 大容量临时盘，避开慢速上游与 /tmp 空间不足
sudo AILG_BASE=https://your-mirror.example.com GBOX_TMP=/vol1/tmp bash xy_ailg.sh
```

```bash
# 用自建脚本分发源做一键安装
bash -c "$(curl -fsSL https://your-mirror.example.com/install.sh)"
```

---

## 重要提醒

**1. 本仓库不含任何镜像或资源**

只包含 4 个 shell 脚本（约 350 KB）。所有 Emby 镜像（完整版约 115 GB）、配置镜像、元数据都从 `AILG_BASE` 指向的上游服务器拉取。上游是作者自费维护的服务器，**公开分发前请务必换成你自己的源**，否则会给原作者带来带宽压力。

**2. 上游会变，脚本可能失配**

脚本依赖上游文件的固定结构与校验特征（`GB_version`、`ailg_sha_remote.txt`、镜像文件名等）。上游更新后可能出现文件名变更、校验失败。建议：

- tag 住你自己的版本
- 需要跟随上游时，用 `AILG_BASE` 指向你测试过的镜像快照

**3. 这是魔改脚本，风险自负**

会操作 Docker 容器、重建网络、挂载 loop 镜像、改写 `/etc/rc.local` 或 `/etc/systemd/system`。请先备份，且不要在生产环境试。

**4. `sudo` 会重置环境变量**

`sudo bash xy_ailg.sh` 里设的 `GBOX_TMP` / `AILG_BASE` 会丢失，静默回落到默认值。要么写在 `sudo` 后面（`sudo GBOX_TMP=/vol1/tmp bash ...`），要么加 `-E`。

---

## 出处与致谢

- 原始脚本：[AI老G](https://space.bilibili.com/252166818) · <https://ailg.ggbond.org>
- 小雅资源：[xiaoya](https://github.com/DDS-Derek/xiaoya-alist) 生态

原作者的声明照旧有效：不保证适用每个人的环境，请勿用于商业用途。详见 [LICENSE](LICENSE)。