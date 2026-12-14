# 更新记录

本仓库从 AI老G 的 G-Box 安装脚本（上游 `GB_version` = `GB.261213.1437`）裁剪而来。
版本号从 0.1.0 起算，与上游版本号无关。

---

## v0.1.4 补丁 2

7. **单文件下载失败导致整轮中断**。NAS 复验时 `xy_ailg.sh` 成功、`xy_utils.sh` 连续三个源全失败（加速站瞬时断流最典型的表现就是连接建立后 0 字节断开）。下载参数改为 `--retry 2 --retry-delay 1 --retry-connrefused`，限速判死阈值从 5KB/s×20s 放宽到 2KB/s×30s（国内链路起步阶段常被误杀），失败时把 curl 的真实报错打出来而不是只显示「下载失败」。
8. **补一个备用加速站**。`github.tbedu.top` 已长期不可用，加入 `tvv.tw` 排在它前面。

## v0.1.4 补丁

6. **下载进度里部分文件显示「总大小未知」**。走加速站时 `curl -sIL` 会拿到多段响应（302 + 200），旧逻辑取最后一条 `Content-Length`，不稳定；chunked 响应干脆没有。改为「`Content-Length` 与 `Content-Range` 取最大值」，仍未取到再用 `Range: bytes=0-0` 探查一次。

## v0.1.4

### 真机实测反馈修正（NAS 端到端一轮跑完发现的问题）

1. **第一轮检测 45 秒偏慢**。Docker Hub 探测从 3 次（connect 8s / max 12s）压到 2 次（connect 5s / max 9s），最坏 18 秒；国内环境本来就常态超时，多试一次只多等不多个结果。
2. **GitHub 直连探测加了早停**。原来是固定跑满 3 次取 2 次达标，好网络也要等三次；现在两连成立即判通、两连败立即判死，最好情况 2 秒出结论，最坏 24 秒。
3. **加速站误判为全挂**。NAS 上 `ghfast.top` 明明能下，却被判成不可用后退回裸直连（145.9KB 的脚本从 0B 卡到 4KB 起步）。原因是 `probe_accel` 只试一次、阈值 100000 字节，链路抖一下就判死。改为重试 2 次、阈值降到 50000 字节。
4. **主程序重复探测网络**。第五步虽然 `export GBOX_NET_READY=1`，真机上 `fuck_docker` 仍完整跑了一遍 45 秒探测。现改为「export + 行内变量前缀」双通道传递，并在启动前 `grep` 校验下载到的主脚本是否带短路逻辑，命中旧版会提前 WARN（`raw.githubusercontent` 有 CDN 缓存滞后）。
5. **`GitHub加速站（手动指定）: https://`** 这种半截输出。`https://` 是内部的直连哨兵值，现在显示为「无需加速（直连模式）」。

---

## v0.1.3

### 网络准备整体前移到安装器，一次检测走完全程

原先要经历两轮探测：`install.sh` 判一次直连、`xy_ailg.sh` 启动再判一次，中间还夹着下载，用户看不到进度也不知道在等什么。现在五步串成一条直线：

```
第一步  检测本地网络（Docker Hub + GitHub 并行）
第二步  Docker Hub 不通 → 并行测速镜像源 → 真实拉取验证 → 写 docker_mirrors.txt
第三步  GitHub 不通 → 测加速站 → 选定下载源
第四步  下载三个脚本（逐文件显示 已下载/总大小 百分比）
第五步  启动主程序
```

- **网络检测带实时状态**：并行探测期间显示转轮、两项各自的完成状态和已用秒数，结束后输出结论表（✔/✘ + 用时）
- **不再询问**：通了就跳过，不通就自动配加速；想强制直连设 `GBOX_NO_ACCEL=1` 环境变量
- **镜像源测速改为并行**：10 个源同时发起 HEAD 请求，4 秒左右出结果（原先串行逐个测，最坏接近 2 分钟）；排序后取最快的前 2 名做 `docker pull hello-world` 真实验证，通过才写入
- **已有 `docker_mirrors.txt` 直接复用**，不覆盖用户已有配置
- **下载进度逐字节刷新**：`xy_ailg.sh  [ 60.0KB / 145.6KB  41% ]`，每 0.2 秒刷新一次；总大小由 Content-Length 取，取不到时退化为只显示已下载量
- **探测结论下发主脚本**：`GBOX_NET_READY=1` + `skip_choose_mirror=Y` + `gh_proxy`，`fuck_docker()` 入口直接 return，主程序启动时不再重复探测（省掉一整轮 45 秒）
- 单独运行 `xy_ailg.sh`（不经安装器）时行为不变，仍走自身的探测逻辑

### 修正

- 写入配置目录失败时给出明确提示并跳过，不再抛裸 shell 错误

---

## v0.1.2

### 修复：两处「GitHub 直连可用」判断标准打架

上一版里 `install.sh` 与 `xy_utils.sh` 对同一个网络给出了互相矛盾的结论：前者判「直连不可用」于是走加速站，后者判「可用」于是把 `gh_proxy.txt` 写成直连。结果是安装包用加速站很快，后续脚本再从 GitHub 拉配置时又退回到 8KB/s 的裸直连——正是本版要解决的超时问题。

- `check_github_direct()` 判据改为与 `install.sh` 的 `probe_http()` 完全对齐：15 秒内必须把真实脚本拉到 **>100KB**，只认 HTTP 200
- 探测目标从 `octocat/Hello-World` 的几十字节 README 换成真正要下载的 `xy_ailg.sh`
- 新增 `GBOX_PROBE_URL`：`install.sh` 把自己的探测地址导出去，两处用同一个目标，改仓库名时只需改一处
- **门槛收紧为「3 次里至少 2 次达标」**：NAS 实测链路常出现"1 次通、2 次 000"（判定耗时 7 秒后紧跟一次 8 秒超时），只要求"有 1 次成功"仍会把后续拉文件推下悬崖；两处探测同步改为 2/3

### 修复：非交互环境主菜单死循环

在管道或脚本里调用时 stdin 是 EOF，主菜单的「输入错误，按任意键重新输入」会反复递归刷屏（实测刷过 6740 行）。现在 `main_menu()` 入口检测 `[ ! -t 0 ]` 直接退出并给出提示；确需脚本化调用可设 `GBOX_ALLOW_NONTTY=1` 并走子命令。

### 新增：安装路径给推荐值，同时可自由修改

- 新增 `ask_install_path()`：列出推荐路径，**直接回车采纳**，也可输入任意绝对路径；自动去掉末尾斜杠、校验必须是绝对路径、目录不存在时按原版 `check_path` 逻辑创建
- G-Box 安装路径推荐值保持 **`/etc/g-box`**，配置目录检测保持 **`/etc/xiaoya`**，与 AI老G 原版完全一致
- 该路径同时决定 G-Box 容器挂载、`mount_ailg`、`diy_mount.txt`、`emby_server.txt`、`docker_mirrors.txt` 的位置，因此不另起一套目录体系，避免 Emby 挂载、xy-emd 和 img 关联行为与原版产生偏差
- 重装流程保留原版「按 N 重输路径」的入口，仅把提示措辞写清楚

### 优化：启动探测结论复用，少等 45 秒

- `fuck_docker` 探测完把结果通过 `GBOX_GH_DIRECT` 传给 `setup_gh_proxy`，同一次运行内不再重复探测 GitHub
- 实测启动一次原本要等「45 秒探测 + 45 秒复核」，现在只需 45 秒
- 顺手补上 `install.sh` 退出清理漏掉的 `xy_sync.sh`（原先会残留在 `/tmp`）

---

## v0.1.1

### 网络环境自适应（启动不再盲目测速）

- **启动先实测，能直连就不折腾**：同时探测 Docker Hub 与 GitHub 官方域名，两者都能直连时直接跳过全部加速配置，不再无条件跑 2-3 分钟的镜像测速
- **不通才问你**：直连失败时一次性询问「是否启用加速源」，答 N 则全程直连，答 Y 则只给不通的那一项配加速（通的保持直连）
- **探测标准改为「拉得下来」而不是「连得上」**：GitHub 探测目标改成真正要下载的 `xy_ailg.sh`（147KB），要求 15 秒内拉完。国内常见 200 但只有 1-2KB/s，只看状态码会误判成可用
- **探测失败重试 3 次**：国内链路抖动大，单次失败不代表不通，重试把误判压下去
- **两项并行探测**：Docker Hub 与 GitHub 互不依赖，串行会让等待翻倍
- **只认 HTTP 200**：301/302 常是被劫持或运营商插页，不能算通

### 下载链路

- **源优先记忆**：第一个文件下载成功后会记住这个源，后续文件直接命中，不再每个文件都把失败源重试一遍
- **超时与速度阈值收紧**：`--max-time 300` → `120`，`--speed-limit 1024` → `5120`。原本直连半死不活时要白等 5 分钟才换源，现在 20 秒内低于 5KB/s 就自动切
- 下载源顺序由实测结果决定：直连通就直连优先，不通就加速站优先

### 打包

- `pack.sh` 排除 `.bak` / `.git` / `.gitignore`，发布包从 244KB 降到 76KB

---

## v0.1.0

首个可用版本，对应四脚本合计 7026 行（上游 8565 行）。

### 移除

- **Jellyfin 整体移除**：`user_jellyfin`、`get_jellyfin_image`、`get_jf_media_path`、两套 docker run 分支、img 白名单中的 jellyfin 条目全部删除；`xy_sync.sh` 固定 Emby 单模式
- **夸克分享 / PikPak**：相关安装分支删除；`115 完整版` 镜像本身仍含 PikPak 数据
- **内置 sun-panel**：固定关闭，不再询问
- **开心版 Emby**（`get_emby_happy_image` / `happy_emby`）：删除
- **G-Box 自动更新**：删除，避免上游更新覆盖本地改动
- **旧版单 loop 重建**（`legacy_emby_rebuild`）：删除
- **一键重装系统**（`dd_xitong`）：整块删除
- **原版第 4 项"镜像重装/同步 config"**：删除（这个菜单项原本 case 被注释、输入必报错，属于坑位）
- **周边"常用镜像下载"**（`docker_image_download`，91 行）：删除，菜单 12 项 → 11 项并重编号
- **`infuse_api_key_jf.txt`** 两处写入：删除（Jellyfin 已无消费者）
- **注释掉的死代码**：`# docker start`、`# sleep 5`、整块 `mount_type` 分支

### 新增 / 修复

- **GitHub 加速站（重写）**：原版 `setup_gh_proxy` 只有定义和 `export -f`，从未被调用。现改为三级优先（环境变量 → `gh_proxy.txt` 缓存 → 自动测速），新增 `gh_curl()` 统一包装 5 个 GitHub 域名，接线点放在 `fuck_docker()` 末尾，初始化说明补第 7 条
- **加速站健康检查**：超时 5s → 15s 且最多 2 次；`ipinfo.io` 拿不到国家码时按国内处理；全部失败时明确 `WARN` 回退直连
- **loop 检测卡死**：`curl -o /tmp/loop_test.img` 无超时、失败即删，在 1 KB/s 网络下卡死 2 分钟。改为断点续传 `-C -` + 失败不删 + 本地缓存复用；"3 次下不完就 exit 1" 改为"询问是否跳过（默认 Y）"
- **12 处网络请求加超时**：`mount_ailg` 120s、`runlike` 120s、`externalPlayer.js` 120s、`share_resources.sh` 30s、`GB_version` 20s、`ailg_sha_remote.txt` 20s、README 探测 20s、安装包下载 300s；大文件改用 `--speed-time 60 --speed-limit 1024` 判速率而非总时长
- **`GBOX_TMP` 统一临时目录**：87 处硬编码 `/tmp` 改为变量（默认仍是 `/tmp`，零行为变化），支持 `GBOX_TMP` / `TMPDIR` 覆盖
- **多实例互踩**：`container_update_${emby_name}` 缺 PID 后缀，12 处补 `_$$`
- **`rm -rf` 空值保护**：`update_data` 与 loop 清理改为 `"${GBOX_TMP:?}/..."`，同时修掉 `*` 被引号包住导致通配符失效
- **`ensure_runlike()` 公共函数**：`emby_close_6908_port` 与 `modify_container_interactive` 两处重复的 30 行架构检测 + 下载逻辑合并；改为缓存复用（原来每次调用都重下 3 MB 二进制再删掉），下载写 `.part` 后 `mv`，避免中断留下半个文件
- **`clear` 兜底**：`TERM` 为空的非交互环境不再报 `'unknown': I need something more specific`
- **Emby 速装菜单收敛**：默认版本 4.8.10.0 → 4.9.0.38；只留「115 完整版」与「115 Lite 版」，删除 `f4_select == "9"` 死分支，外层判断 `== "1"` → `== [12]`

### 分发

- `install.sh` 支持 `XY_INSTALL_BASE` 自建源，默认走 GitHub raw + 两个加速站
- `install.sh` 增加**本地模式**：同目录存在 `scripts/` 时跳过下载直接执行
- `GH_OWNER` / `GH_REPO` / `GH_BRANCH` 三个变量集中在文件头部，发布只需改 `GH_OWNER`