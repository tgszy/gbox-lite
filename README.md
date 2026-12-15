# gbox-lite

> 小雅全家桶（G-Box / 小雅 Emby）安装脚本的精简 fork 版。
> 保留完整安装能力，去掉 Jellyfin、夸克分享、PikPak、内置 sun-panel 等用不到的部分，并修补了几处会长时间卡死或静默失败的地方。

基于 [AI老G](https://space.bilibili.com/252166818) 的 G-Box 安装脚本裁剪而来，**不是重写，也不是替代品**：调度逻辑、镜像、资源全部沿用上游，本仓库只改脚本本身。

---

## 这个仓库改了什么

### 相对上游

| 项目 | 原版 | gbox-lite |
|---|---|---|
| Jellyfin | 完整支持，含独立安装分支、镜像白名单、专属 API Key | **整体移除**，固定 Emby 单模式 |
| 夸克分享 / PikPak | 支持 | 移除（115 完整版仍含 PikPak 数据镜像） |
| 内置 sun-panel | 支持 | 移除，固定关闭 |
| 开心版 Emby | 周边菜单可切换 | 移除 |
| G-Box 自动更新 | 支持 | 移除（避免上游更新覆盖本地改动） |
| 旧版单 loop 重建 / 一键重装系统 | 支持 | 移除 |
| Emby 速装版本 | 4.8.10.0 / 4.9.0.38 多版本 | 只留 **4.9.0.38**，分「115 完整版」与「115 Lite 版」 |
| 周边菜单 | 12 项 | **12 项**（删「常用镜像下载」死代码，加「Emby 建议优化」） |
| 网络请求 | 多处无超时，慢网会静默卡死 | **全部加超时上限**；大文件按传输速率判定，不按总时长 |
| GitHub 加速 | `setup_gh_proxy` 是死代码，从未被调用 | **重写并接线**，且把整条网络准备前移到安装器：一次探测 → 定加速站 → 并行下载 → 配镜像源 → 启动主程序 |
| 临时文件 | 硬编码 `/tmp`，多实例互踩 | 统一走 `GBOX_TMP`（默认仍是 `/tmp`），并给容器配置文件加 PID 后缀 |

### 后续自己修的问题

| 问题 | 表现 | 处理 |
|---|---|---|
| **4567 面板填表太折腾** | 装完容器还要开网页手工填 115ck、功能开关、外网地址，重启后再回脚本装 Emby | 主菜单加第 3 项，**脚本内一次配完并自动重启** |
| **pg / zx 资源包永远下不下来** | 容器内 Java 自带 4 个加速站全挂，裸连 releases 磨一两小时，落地是 40 MiB 整的半截 zip，`unzip` 报错，目录始终为空 | 宿主机预取 + `unzip -t` 校验通过后再交给容器 |
| **三类加速串线** | Docker 镜像站、GitHub 加速站、局域网代理混用，会把下载拖死 | 三条通道职责分离，各管各的 |
| **功能跑完就被踢出脚本** | 每个模块结尾 `exit`，想再做一个操作得从头跑菜单 | 模块放进子 shell，出口统一成一条「按任意键返回」，成功 5 秒自动返回 |
| **收尾提示叠两层** | 装完爬虫先出「按任意键返回主菜单」，紧跟又弹一个 b/q 选择框，得连按两次 | 删掉 22 处内层等待，出口只留一处；周边功能做完留在原菜单 |

脚本合计 6 个文件、9684 行、约 391 KB。

---

## 功能一览

**主菜单**

```
1、安装 / 重装 G-Box
2、安装 / 重装 小雅 Emby（老G速装版）
     ├ 1、115 完整版 4.9.0.38
     └ 2、115 Lite 版 4.9.0.38（无 PikPak 数据，适合无梯子环境）
3、一键配置 4567 面板（115ck / 功能开关 / 外网地址）
X、卸载 / 扩容 / 挂载 等周边功能（12 项）
q、退出
```

**周边 12 项**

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
12. Emby 建议优化（缓存 / 连接 / 反代 / CoverArt 等 7 项，勾选执行）

所有功能跑完只出一次提示：`按任意键返回主菜单（5 秒后自动返回）`，不按也会自己走，只有出错的流程才停住等你按。周边 12 项里除扩容、修 Docker、关端口这三项，其余做完都留在原菜单，能接着选下一项。

---

## 快速开始

### 方式一：一键安装（国内推荐，带 GitHub 加速）

```bash
bash -c "$(curl -fsSL https://ghfast.top/https://raw.githubusercontent.com/tgszy/gbox-lite/main/install.sh)"
```

这一条就是完整安装：进来先测网络、定好 GitHub 加速站、并行下载脚本，脚本到手后再配 Docker 镜像源并启动主菜单。国内网络直接用它。

### 方式二：直连安装（海外或已有代理）

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/tgszy/gbox-lite/main/install.sh)"
```

能直连 GitHub 和 Docker Hub 时这条更干净，脚本检测到两项都通就会跳过全部加速配置。

> 仓库地址在 `install.sh` 第 30–32 行（`GH_OWNER` / `GH_REPO` / `GH_BRANCH`），当前指向 `tgszy/gbox-lite`。fork 到别的账号改这三行即可。

### 运行起来会看到什么

```
第一步  检测本地网络      Docker Hub 与 GitHub 并行探测，带转轮和已用秒数（约 1-6 秒）
第三步  确定脚本下载源     直连 + 5 个加速站（+ 局域网代理，若有）并行比吞吐，取最快（最多 8 秒）
第四步  下载脚本           5 个文件同时下，一行汇总进度（约 1-3 秒）
第五步  启动主程序         网络结论直接传进去，不再重复探测一遍
          ↳ 顺带配 Docker 镜像源（前 3 名并行验证，最多 20 秒）
```

> Docker 镜像源排在脚本下载**之后**：它只影响后面拉 Emby 镜像，跟下脚本无关。
> 原来排在第二步，Docker Hub 不通时要白等两三分钟才看到菜单。

- 全程自动，不再反复问 `[Y/n]`。
- 检测结论会记忆到配置目录（`docker_mirrors.txt` / `gh_proxy.txt`），下次运行直接复用，省掉几十秒测速。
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

主脚本通过 `source "$(dirname "$0")/"` 加载同目录的 `xy_utils.sh`、`xy_sync.sh`，几个文件必须放在一起。单独跑主脚本时网络探测由它自己做。

详细步骤、交互说明、常见问题见 [INSTALL.md](INSTALL.md)。

---

## 4567 面板一键配置

装完 G-Box 后不用再开网页填表。主菜单第 3 项会问你要配的每一项，**每项先显示当前值，直接回车 = 保持不动**，只有你改的才写进去，最后汇总确认一遍。

覆盖范围：

| 分类 | 项目 |
|---|---|
| 115 账号 | cookie、主账号开关、是否走代理 |
| 高级设置 | 清理「我的接收」目录、115 清理安全密码、阿里快传 115、重启自动更新、网盘文件删除延时 |
| Emby 内存 | 自动清理开关、阀值（MB）、监控间隔（分钟） |
| 外网地址 | Emby / Alist 反代地址 |

配完可以直接选重启，让开关生效。

**为什么走 API 而不是改数据库**：面板运行时 `atv.mv.db`（H2 内嵌）被 Java 进程独占打开，外部写会锁冲突或损坏库。面板自己对配置的读写全都过 `/api/settings`，鉴权头是 `X-ACCESS-TOKEN`。

也可以单独跑：

```bash
python3 scripts/gbox_panel.py wizard        # 交互向导
python3 scripts/gbox_panel.py account       # 查看 115 账号（cookie 自动脱敏）
python3 scripts/gbox_panel.py set delete_delay_time=3 ali_to_115=true
python3 scripts/gbox_panel.py url --emby https://emby.example.com --alist https://alist.example.com
python3 scripts/gbox_panel.py restart
```

cookie 走 stdin 传入，不会出现在 `ps` 的进程命令行里。唯一躲不掉的交互是粘贴 230 字符的 cookie。

---

## 目录结构

```
gbox-lite/
├── install.sh              # 一键入口：网络检测 → 选加速站 → 并行下载 → 配镜像源 → 执行主脚本
├── scripts/
│   ├── xy_ailg.sh          # 主脚本：菜单、安装编排、周边功能（4498 行）
│   ├── xy_utils.sh         # 工具库：环境检测、镜像加速、loop、代理（3042 行）
│   ├── xy_sync.sh          # 小雅 Emby 数据同步（592 行）
│   ├── share_resources.sh  # 小雅资源清单（231 行，收进仓库避免每次联网）
│   └── gbox_panel.py       # 4567 面板配置工具（542 行，纯标准库无依赖）
├── INSTALL.md              # 一键脚本使用说明
├── CHANGELOG.md            # 版本变更流水
├── LICENSE
└── README.md
```

---

## 环境变量

| 变量 | 默认值 | 作用 |
|---|---|---|
| `AILG_BASE` | `https://ailg.ggbond.org` | **上游资源基址**：镜像 img、`mount_ailg`、`runlike`、`GB_version` 全部从这里拉 |
| `GBOX_TMP` | `${TMPDIR:-/tmp}` | 脚本运行时临时目录。路径不能含空格 |
| `XY_INSTALL_BASE` | GitHub raw 地址 | `install.sh` 的脚本下载源，可指向自建反代 |
| `GBOX_LAN_PROXY` | 无 | 指定局域网代理参与脚本下载测速，如 `http://192.168.0.111:20171` |
| `GH_OWNER` / `GH_REPO` / `GH_BRANCH` | `tgszy` / `gbox-lite` / `main` | 仓库位置，fork 后改这三项 |
| `GBOX_NO_ACCEL` | 空 | 设为 `1` 则跳过全部加速配置，强制直连 |
| `GBOX_ALLOW_NONTTY` | 空 | 设为 `1` 允许在非交互终端跑（配合 `bash xy_ailg.sh g-box` 这类子命令） |
| `GBOX_API` | `http://127.0.0.1:4567` | `gbox_panel.py` 访问的面板地址 |
| `GBOX_PANEL_USER` / `GBOX_PANEL_PASS` | `admin` / `admin` | 面板登录凭证 |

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

只包含 5 个 shell 脚本 + 1 个 Python 工具（约 391 KB）。所有 Emby 镜像（完整版约 115 GB）、配置镜像、元数据都从 `AILG_BASE` 指向的上游服务器拉取。上游是作者自费维护的服务器，**公开分发前请务必换成你自己的源**，否则会给原作者带来带宽压力。

**2. 上游会变，脚本可能失配**

脚本依赖上游文件的固定结构与校验特征（`GB_version`、`ailg_sha_remote.txt`、镜像文件名等）。上游更新后可能出现文件名变更、校验失败。建议 tag 住自己的版本；需要跟随上游时，用 `AILG_BASE` 指向测试过的镜像快照。

**3. 这是魔改脚本，风险自负**

会操作 Docker 容器、重建网络、挂载 loop 镜像、改写 `/etc/rc.local` 或 `/etc/systemd/system`。请先备份，且不要在生产环境试。

**4. `sudo` 会重置环境变量**

`sudo bash xy_ailg.sh` 里设的 `GBOX_TMP` / `AILG_BASE` 会丢失，静默回落到默认值。要么写在 `sudo` 后面（`sudo GBOX_TMP=/vol1/tmp bash ...`），要么加 `-E`。

**5. 网络环境三件事分清**

Docker 镜像走镜像站，GitHub 文件走加速站，容器内 Java 拉 GitHub 走局域网代理——三者不要互相套用。

---

## 出处与致谢

- 原始脚本：[AI老G](https://space.bilibili.com/252166818) · <https://ailg.ggbond.org>
- 小雅资源：[xiaoya](https://github.com/DDS-Derek/xiaoya-alist) 生态

原作者的声明照旧有效：不保证适用每个人的环境，请勿用于商业用途。详见 [LICENSE](LICENSE)。