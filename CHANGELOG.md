# 更新记录

本仓库从 AI老G 的 G-Box 安装脚本（上游 `GB_version` = `GB.261213.1437`）裁剪而来。
版本号从 0.1.0 起算，与上游版本号无关。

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