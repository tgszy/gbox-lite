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

### v0.1.18 / v0.1.19：外部审计修复

一次外部代码审计把 6 个文件全文过了一遍（含 shellcheck + 与 Emby 4.9/4.10 程序集交叉核对），报了 12 高危 / 21 中危 / 15 低危，并列出 19 条确认误报。第一批只修「不改就会毁东西」和「改了等于没改」的九处，全部是确定性 bug，不动任何交互流程。

| 问题 | 表现 | 处理 |
|---|---|---|
| **容器恢复函数从未注册** | `restore_single_container()` 定义在 `return 0` 之后，bash 运行时不会注册。无 jq 的机器点「更新镜像」→ 旧容器删了、配置清单被 `rm -f`、无法恢复，只能重装 | 函数体前移到 `restore_containers_simple()` 第一句 |
| **解压失败被报成「处理成功」** | `docker wait` 自身的退出码恒为 0，容器真实退出码被 `>/dev/null` 丢掉。断流、磁盘满、404 全都照样打印成功，然后 `rm -f` 删掉下载缓存 | 取标准输出 + 判空，失败打印容器尾部 30 行日志 |
| **等 G-Box 启动时把脚本自己打死** | `kill -USR1 $$` 无对应 trap，SIGUSR1 默认动作是终止进程 →「启动成功」刚打印，主脚本就没了，后面接网络、写 `emby_server.txt` 全不执行 | 改为轮询 `/opt/alist/log/alist.log`，不再用信号 |
| **下载到前 4KB 就算成功** | 各脚本的校验标记分别位于全文 1.3%–5.3% 处，截断文件也能通过，然后被 `chmod +x` 执行，跑到建容器才崩 | `curl -f` + 退出码落盘 `.rc` + 每个脚本末行 `# EOF:<文件名>` 三道关 |
| **带 `:ro` 的挂载把安装打挂** | 拼接参数时丢了 `-v` 前缀，`/vol6/video:/strm:ro` 被 docker 当成镜像名；而旧 g-box 已被 `rm -f` | 补回 `-v` |
| **CORS 补丁一直是 no-op** | sed 表达式里的内层双引号被外层吃掉，模式少了 `"`，永远匹配不到 | 改 `\"`，备份改 `[ -f ] || cp` 保证始终是干净原件 |
| **关闭 6908 时不校验就删容器** | `sed` 无匹配也返回 0，模板没改成功照样 `docker rm --force`，重建后 6908 仍开着、`only_for_emby` 没接上 | 删前逐项校验模板 + 原容器改名做回滚点，新容器失败自动改回来 |
| **清单下好又被自己删掉** | `local file_name` 写在 `if` 分支里，未选中的轮次沿用上一轮的值，正好删掉刚下好的那份 | 循环体开头无条件赋值 |
| **爬虫容器没起来也报成功** | `docker run` 失败仍打印「安装成功了」，而旧容器已在前面 `rm -f` | 判返回值，失败列出残留容器 |

第二批（v0.1.19）修的是「写了等于没写」和静默失效：

| 问题 | 表现 | 处理 |
|---|---|---|
| **第 6 项字段名根本不存在** | 写的是 `VacuumDatabaseOnShutdown`，Emby 只有 `VacuumDatabaseOnStartup`（且只在启动时 VACUUM）。读不到 → 永远显示「未配置」→ 勾选后静默跳过 | 改对字段名，label 改「启动全量整理」 |
| **第 4 项改错字段** | `IsBehindProxy` 只管 HTTPS 重定向，不改客户端 IP。真开关是 `ProxyHeaderMode`，默认值是「仅远程地址」，同机反代时会丢掉 `X-Forwarded-For` | 改设 `AllAddresses`，界面按中文显示四种取值 |
| **播放器补丁重复叠加** | 每跑一次多一个 `<script>`；备份无条件覆盖，第二次把「已打补丁」的版本备份进去，按 `r` 恢复不出来 | 注入前判重，备份只做一次，恢复分支改在容器内判断 |
| **重构容器用 `eval` 拼串** | 挂载路径含空格/引号/`$()` 时参数被拆坏，严重时后半句在宿主执行 | 全部改数组 `cmd+=(-v "$s:$d")` |
| **无 jq 分支只留最后一个挂载** | `mounts="$line"` 是覆盖赋值，多挂载/多环境变量时前面的全丢 | 改数组追加 |
| **清理 loop 时把正在用的摘掉** | `cleanup_invalid_loops` 无参调用 → 保护列表为空，`.loop` 文件一丢就会 `umount -l` 正在播放的 img | 传入当前 img 路径 |
| **配置目录含空格会被截断** | `"$name $dir"` 拼接后 `awk` 切回，截断值一路传到 `rm -rf` | 改两个平行数组 |

脚本合计 6 个文件、9958 行、约 412 KB。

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
│   ├── xy_ailg.sh          # 主脚本：菜单、安装编排、周边功能（4593 行）
│   ├── xy_utils.sh         # 工具库：环境检测、镜像加速、loop、代理（3085 行）
│   ├── xy_sync.sh          # 小雅 Emby 数据同步（605 行）
│   ├── share_resources.sh  # 小雅资源清单（239 行，收进仓库避免每次联网）
│   └── gbox_panel.py       # 4567 面板配置工具（544 行，纯标准库无依赖）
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

只包含 5 个 shell 脚本 + 1 个 Python 工具（约 412 KB）。所有 Emby 镜像（完整版约 115 GB）、配置镜像、元数据都从 `AILG_BASE` 指向的上游服务器拉取。上游是作者自费维护的服务器，**公开分发前请务必换成你自己的源**，否则会给原作者带来带宽压力。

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