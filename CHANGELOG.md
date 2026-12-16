# 更新记录

本仓库从 AI老G 的 G-Box 安装脚本（上游 `GB_version` = `GB.261213.1437`）裁剪而来。
版本号从 0.1.0 起算，与上游版本号无关。

---

## v0.1.20

第三批：低危 16 条全部处理，外加审计报告里剩下的最后一条高危（H3）。低危里 6 条有实际后果，其余是死代码、残留、垃圾镜像一类「不干净但不出事」的，按「能删就删、该清就清」一并收掉。

### H3：Unraid `/boot/config/go` 可能被清空

这是整个报告里唯一没动过的高危，原因倒不是难改，是它只在 Unraid 上触发（判据 `[ -f /etc/unraid-version ]`），fnOS 走的是 systemd 分支，碰不到这个文件。但公开仓库别人可能真跑在 Unraid 上，而且这个文件是整机启动脚本，改坏了不可逆。

原来两行：

```bash
grep -v "mount_ailg" /boot/config/go > ${GBOX_TMP}/config.go.tmp 2>/dev/null
mv ${GBOX_TMP}/config.go.tmp /boot/config/go
```

三个坑叠在一起：grep 失败或 `GBOX_TMP` 不可写时，`mv` 会把启动脚本覆盖成 0 字节；宽匹配 `mount_ailg` 会把**其它镜像**的自启行一起删掉；写完不校验。

现在：只匹配本脚本自己写过的那种行（`^sleep 60 && .../mount_ailg "…"`），先 `cp -p` 备份，用 `cat >` 原地写（`/boot` 是 vfat，`mv` 会换 inode），写失败从备份恢复，最后一条追加也判返回值。

这里有个自己踩到的坑值得记一下：第一版写的是 `if ! grep ...`，而 `grep -v` 在「所有行都被过滤掉」时退出码是 **1**，会被 `!` 判成读取失败——等于又造了一个不可达分支（和 L9 一模一样的错误）。改成先存 `go_rc` 再判：`>1` 才算出错，`0` 和 `1` 都是正常结果。

四个场景都做了实测：

| 场景 | 结果 |
|---|---|
| 旧行 + 其它行（含 `#!/bin/bash`、自定义行） | 其它行完整保留，旧行清掉，新行追加 |
| 空文件 | 不破坏，正常追加 |
| 只有本脚本那一行 | 清掉后追加，不留重复行 |
| 文件不存在 | 跳过清理，直接追加 |

### 同类问题：4 处 `sed -i '/mount_ailg/d'` 一刀切

添加和移除自启项时，原来一律删掉**所有**含 `mount_ailg` 的行。挂两个 img 时，配置第二个就会把第一个的自启项删掉。新增 `drop_mount_line()`，按 img 路径精确匹配（双引号、单引号两种写法都覆盖），grep 出错时不动原文件。5 个用例通过：多 img 只删自己、只剩一行删完变空、无匹配内容不变、文件不存在、单引号写法。

`/etc/rc.local` 的三处（新增前清理、群晖移除、rc.local 移除）和 `/boot/config/go` 的移除分支都换成了它，Unraid 移除前额外 `cp -p` 一份带时间戳的备份。

### 有实际后果的六条

**1. 开机自启日志里的退出码永远是 0（L6）**

wrapper 里是这么写的：

```bash
/usr/bin/mount_ailg "$IMG_PATH"
echo "=== $(date '+%Y-%m-%d %H:%M:%S') 挂载完成，退出码: $? ==="
```

同一行里的 `$(date)` 是命令替换，**bash 执行它时就已把 `$?` 改成 date 的退出码**，等 echo 展开时读到的是 0。实测（函数 `return 7`）：

```
旧写法: 08:44:57 退出码: 0
新写法: 08:44:57 退出码: 7
```

于是 NAS 重启后 img 挂载失败，`/tmp/mount_ailg_boot.log` 里照样写「退出码: 0」，人只会往别处找。现在先 `rc=$?` 再打印。

**2. 面板 `url` 命令不校验协议头（L15）**

`gbox-panel url --emby emby.example.com`（漏 `https://`）会把这一串原样写进 `/data/embyurl.txt`，Emby 对外宣告的外网地址整条是错的。症状是外网能连、播放器却打不开——和内网/外网、302、播放器的所有排查方向都对得上，唯独不像「少打了七个字符」。

现在落盘前规范：缺协议自动补 `https://` 并提示，`ftp://` 之类直接拒，只有 `http://` 没有主机名的也拒：

```
'emby.fnnas.xx.kg'    -> 补成 https://emby.fnnas.xx.kg
'HTTP://A.B'          -> http://A.B        （scheme 统一小写）
'http://localhost:8096' -> 原样通过
'http://'             -> 拒绝：缺少有效主机名
'ftp://x.y'           -> 拒绝：不支持 ftp://
```

**3. `temp-gbox` 失败后会重装第二遍（L7）**

```bash
[ -z "$2" ] && temp_gbox || temp_gbox $2
```

`&&...||` 不是 if/else：`temp_gbox` 返回非 0 时，`||` 右边会**拿空参数再跑一遍**。实测旧写法调用 2 次、新写法 1 次。改成显式分支。

**4. 优化菜单的 printf 少一个参数（L3）**

格式串 `"%d) [%s] %s%s -> %s%s\n"` 有 6 个占位符，只传 5 个参数，末尾 `%s` 恒空。属于排版错误，改掉。

**5. `GBOX_API_TIMEOUT` 写错就崩栈（L16）**

`int(os.environ.get("GBOX_API_TIMEOUT", "20"))` —— 写成 `20s` 直接 `ValueError` traceback。改 `_env_int()`：非整数打一行提示、回落默认，`<=0` 也回落。

同批修 `_ask_bool`：原来只认字符串 `"true"`，面板返回 JSON 真布尔时走 fallback，界面显示的是猜的值。现在 bool / str / 数字 / None 都能正确取当前值。

**6. 未入选的加速源留下垃圾镜像（L11）**

加速源验证靠 `docker pull hello-world`。原代码在「选中」分支里才 `docker rmi`，没选中的源拉下来的镜像就留在本地了——镜像拉到本地跟选没选中无关。改为验证结束后对所有候选源统一清一遍。

### 按 b 返回之后还要再看 5 秒倒计时

交互提示里到处写着「按 b 返回上级菜单」，但按完 b 之后仍会弹「按任意键返回（5 秒后自动返回）」，得再等一遍。原因是取消分支也 `return 0`，外层 `gbx_sub` / `gbx_run_module` 把它当成「执行成功」，于是走成功路径的倒计时。

这属于自己给自己定的约定没贯彻：脚本里本来就有 `exit 99 = 退出整个脚本`，缺的是「用户主动返回」这一档。

现在加 `GBOX_CANCEL_SIGNAL=90`：凡是 b 返回、q 取消、`read` 遇 EOF 这几类「用户不想继续」的路径都返回 90，外层见到直接回上级菜单，不再弹任何提示。改了 12 处：

| 位置 | 原行为 |
|---|---|
| `ailg_uninstall` / 卸载镜像子菜单的 `[Bb]` | `clear; return 0` → 倒计时 |
| `manage_auto_mount` 菜单的 `[Bb]` | `break` 后落到函数末尾 `return 0` → 倒计时 |
| 卸载子循环里的 b | `break 2` 只跳出两层 while，函数照样 `return 0` → 倒计时 |
| `user_selecto`（周边功能菜单）的 `[Bb]` | `clear; break` → 倒计时 |
| Emby 巡检的 3 处 b（无容器手输 / 单容器确认 / 多容器选择） | `return 0` → 倒计时 |
| `emby_tune_49` 参数界面的 q、`read` EOF 的 4 处 | `clear; return 0` → 倒计时 |
| `xy_utils.sh` 容器配置菜单的 `[Bb]` | `INFO 已取消修改; return 0` → 倒计时 |

实测五个分支：`gbx_sub` + 按 b 不打印提示直接继续；`gbx_sub` + 正常完成仍打 5 秒倒计时；`gbx_sub` + 失败仍是 0 秒停住等人看；`gbx_run_module` + 按 b 直接回主菜单；`gbx_run_module` + 正常完成仍倒计时。行为分层没有被破坏，失败路径也不会因为这次改动变成自动跳过。

### 三条网络通道的界限，被自己打破了

脚本开头写着 fork patch 003：Docker 镜像只走镜像站前缀、GitHub 文件只走 GitHub 加速站、g-box 容器内的 Java 才走局域网代理。第 ① 条自己没守住。

线上症状：重装 g-box 时卡在 `docker pull ailg/g-box:hostmode`，**7 分 37 秒零进展**，最后只能 Ctrl+C。实测证据：该进程 `read_bytes` / `write_bytes` 全程为 0，`/var/lib/docker/tmp` 没有下载层文件，而 `dockerd` 挂着两条到 Cloudflare IPv6 的 `ESTABLISHED`、收发队列都是 0。

根因是一条完整的错位链：

| 环节 | 本该如此 | 实际如此 |
|---|---|---|
| install.sh 测速 | 挑出可用源写 `docker_mirrors.txt` | 写了，也传了 `skip_choose_mirror=Y` |
| `docker_pull()` | 读该文件，拼 `<镜像站>/<repo:tag>` | **`skip_choose_mirror=Y` 直接走了 else 分支，裸 `docker pull "${1}"`** |
| 裸 pull 的加速来源 | — | daemon.json 的 `registry-mirrors` |
| 那份列表怎么来的 | 应该只含活着的站 | `fix_docker()` 把 `GBOX_DOCKER_MIRRORS` **5 个原样全量写入**，没测活 |
| 后果 | — | 撞上 `fresno.xyz`（空回复）/ `dockerhub.anzu.vip`（超时），而 dockerd 的 Go HTTP client **不设读超时** → 永久挂住 |

install.sh 认真测出来的源一次没用上，主脚本反而把命交给了一份没测活、且和「候选池」不同来源的列表。三处都改了：

**1. `docker_pull()` 取消裸拉分支**（`xy_utils.sh`）。`skip_choose_mirror=Y` 现在只表示「不必再交互选源」，不再表示「不用拼前缀」。两条路径都从 `docker_mirrors.txt` 取源，拼 `<镜像站>/<repo:tag>`，每个源 `timeout 300` 封顶。只有源文件真的不存在时才直连兜底，且同样封顶。顺带每轮清空 `tempfile`，避免上一轮的 `Digest` 残留把失败误判成成功；`docker pull` 加 `2>&1`，卡住时能看到卡在哪一层。

**2. `fix_docker()` 落盘前先测活**（`xy_ailg.sh`）。写 `registry-mirrors` 前逐个 `curl --head https://<站>/v2/`，`--connect-timeout 4 --max-time 8`，只认 200/401/302/403，其余（5xx/404/000）当场剔除并打印。全挂就不写，宁可不管也不埋雷。

**3. `fix_docker()` 的 `docker pull hello-world` 自检加 `timeout 120`。** 这里原本是「拉不通就回滚配置文件」的保护，但那个裸 pull 没有超时——坏 mirror 会先把它自己挂死，等到用户放弃，回滚永远执行不到。这大概就是线上 daemon.json 里一直留着 5 个源、其中两个早已失效的原因。

验证：`docker_pull` 四条路径（有源成功 / 无源直连 / 无源报错 / 全部失败换源）逐一跑过，调用记录确认**没有任何一次是裸 `docker pull`**；测活段用实测的 5 个站状态模拟，`docker.1ms.run`(401)、`hub.rat.dev`(302)、`docker.adysec.com`(200) 入选，`fresno.xyz` 与 `dockerhub.anzu.vip` 被剔除，全挂场景返回空列表并告警。

### Emby 版本前瞻与重启判定（M9 / M8）

**M9：4.10 会静默失效的字段，现在按版本自动跳过**

`MaxLibraryDbConnections` 在 Emby 4.10 已被移除。原来只是在注释里写一句「仅 4.9」——明年升到 4.10 就是又一次静默失效：界面照样勾、照样写，Emby 根本不认这个字段。

现在进优化菜单时先读一次真实版本（容器内启动日志里的 `Emby Server Version: 4.9.0.38`，读不到再退回任意 `Version: x.y.z`，都读不到按 4.9 处理），4.10 及以上就把这一项显示成灰色不可选：

```
2) [ ] 库连接数          (Emby 4.10.2.0 已移除该字段，自动跳过)
```

输入 `2` 会被拒绝并提示跳过，`9 全选`也不会把这一项带上，写入阶段另有兜底 `_et_na "$i" && continue`。界面底部那行同时显示探测到的版本。

版本判定实测 9 个输入：`4.9.0.38` / `4.9.1.0` 适用；`4.10.0.0` / `4.10.4` / `4.11.1` / `5.0.0` / `10.0.1` 不适用；空值和 `unknown` 按 4.9 处理。

**M8：等「端口通」不够，要等到 HTTP 200**

上一版把 `sleep 5` 换成了端口轮询，但端口 listen 只说明 Kestrel 绑上了监听，库还没加载完照样回 503 或空响应——用户这时点播放，看到的依然是「改完还是很慢」。

容器里没有 curl（`sh: curl: not found`），所以用 bash 的 `/dev/tcp` 手写一个 HTTP/1.0 请求读响应状态行，`/emby/System/Info/Public` 和 `/System/Info/Public` 两个路径都试，`read -t 3` 防止连上却无响应时挂死。三种场景实测：

| 对端 | 判定 |
|---|---|
| 返回 `200` | ready，立刻结束等待 |
| 返回 `503` | 不 ready，继续等 |
| 端口无监听 | 不 ready，继续等 |

总超时仍是 120 秒；超时提示改成「可能还在加载媒体库，或 8096 端口被改过」，并提示去看 Emby 日志。

### 一并清理的七条

| 编号 | 内容 | 处理 |
|---|---|---|
| L4 | `entrypoint_mount`、`host_ip`、`st_alist`、`img_tag` 四个变量只赋值从不使用 | 删除。（`wait_i`/`wait_j` 是 for 循环变量，审计这条算误报，保留） |
| L5 | 扩容流程里一行调试残留 `echo "$local_size $remote_size ..."` | 删除 |
| L9 | `local_config_size=""` 分支不可达（外层已保证那个文件存在） | 连带 `elif` 一起简化为 if/else |
| L10 | `sed -i '1s/^\xEF\xBB\xBF//'` 是 GNU 专有写法，BSD/macOS 的 sed 不认 `\x`，且 `-i` 语义不同 | 改 `od` 探测 + `tail -c +4` 截断，与 `pack.sh` 的 BOM 检测统一。实测 `efbbbf` 开头被正确剥掉、无 BOM 文件不受影响 |
| L12 | 下载落点写死 `${GBOX_TMP}/xy_ailg.sh`，同机开两个终端装会互相截断 | `GBOX_TMP` 改为进程私有子目录 `${GBOX_TMP}/.gbx_install_$$`，`cleanup` 从「逐个文件枚举」改成整目录 `rm -rf`（枚举法漏一个就留垃圾）。并行实测两进程各拿各的目录，父目录不受影响 |
| L13 | `probe_github` 的注释写「15 秒 / 3 次里 2 次」，代码实际是 `--max-time 10` / 2 次里 1 次；且探测只看码和体积不验内容 | 只改注释：把真实参数写对，并说明「万一劫持页压过 100KB 被放行，下载阶段的 `# EOF:` 校验会拦住并换源」。探测逻辑不动 |
| L14 | cron 正则只收 `[0-9*,/-]`，写 `@daily`、`0 3 * * MON` 一律被判格式错误 | 放行 `@daily`/`@reboot` 等宏和 `MON`/`JAN`/`1#2`/`L`/`W`。实测 10 个用例：合法 7 条全过，`0 2 * *`（少一列）、`abc`、`@daily extra`、空串全部拒绝 |

### M16 尾巴：tmpfs 挂载在重建时丢失

`.Source // empty` 已经修过了（不然会重建成 `-v null:/run`），但 tmpfs 类型的 Mount 没有 `Source`，空串被 `[ -n "$source" ]` 跳过 —— 结果是**这个挂载在重建后凭空消失**。补了 `--tmpfs` 分支。三种挂载实测：

```
bind   /vol1/data -> -v /vol1/data:/data
tmpfs  /run       -> --tmpfs /run          （原来直接丢）
volume abc        -> -v /var/lib/docker/volumes/abc/_data:/cfg
```

### L8：一批未加引号的路径

`> $config_dir/xxx.txt`、`-v $target_dir:/image` 这类写法，路径含空格时会被拆成多个参数。已给 7 处重定向和 6 处 `-v` 加上引号。

还剩 `ailg_mount_params` / `config_mount_params` 两个「拼字符串再展开」的变量没动 —— 靠加转义引号是无效的（bash 展开后引号不再生效），要改就得整套换数组，属于 H10 同一类改法，这轮没做。

### `no_proxy` 只放行阿里云盘，115 的 API 与 CDN 全被丢给代理

镜像里的 `/entrypoint.sh` 是这一段：

```sh
if [ -f /data/proxy.txt ]; then
  proxy_url=$(head -n1 /data/proxy.txt)
  export HTTP_PROXY=$proxy_url
  export HTTPS_PROXY=$proxy_url
  export no_proxy="*.aliyundrive.com"     # ← 裸赋值，整体覆盖
fi
```

三件事叠起来：`no_proxy` 只放行阿里云盘；它是**硬赋值**不是 `${no_proxy:-…}`，所以 `docker run -e no_proxy=…` 传进去会被这行盖掉；而它外面裹着 `if [ -f /data/proxy.txt ]`，配了代理才生效，没配代理反而一切正常——所以这个问题只在「配了局域网代理」的机器上出现。

后果是 alist 向 115 换直链时全程走代理。实测（NAS 192.168.0.111，代理 `192.168.0.111:20171`）：

| 路径 | TTFB | 速度 |
|---|---|---|
| 115 CDN 直连 | 0.30 ～ 1.04 s | 3.3 ～ 3.6 MB/s |
| 115 CDN 走代理 | 3.25 ～ 5.68 s | 1.0 ～ 1.5 MB/s |

顺带把 115 的 API 也测了，直连本来就是通的：`115.com` 200/0.80s、`proapi.115.com` 200/0.25s、`webapi.115.com` 405（通，只是方法不对）。

处理是新增 `patch_entrypoint_noproxy()`，在 `docker run` 之后调用：

- **幂等**：先读 `no_proxy` 那行，已含 `115cdn.net` 就直接返回
- **失败降级**：找不到那行（镜像改版）只 WARN，不硬塞
- **备份**：容器内留 `/entrypoint.sh.orig`，改好的整份另存到 `$config_dir/entrypoint.sh.fixed`
- **必须重启**：entrypoint 只在容器启动时读一次，改完不 restart 等于没改
- `temp_gbox` 重建容器的路径也调一次

这里要说清方向：`no_proxy` 是**白名单直连**，列进去的域名根本不经过代理。所以这条改动是**减少**对代理的依赖——代理挂掉、或者代理没有 115 的分流规则，都不再影响 115；反过来，把 115 留在代理里才是把播放链挂在一个外部环节上。

效果：alist 取链的首次耗时 **9.9~13.0 s → 4.8~8.0 s**（二次仍为 1 ms 级）。没根治，剩下的是 115 驱动自己的 `download_cooldown_a=300 / b=250 / c=200`，那是防封号参数，不动。

同时把 `_build_java_proxy_opts()` 的 `nonProxyHosts` 补上 `*.115cdn.net` —— `*.115.com` 盖不住 `cdnfhnfile.115cdn.net`，是两个域。

### docker 镜像源：5 个里 3 个已死，判据本身也是错的

`GBOX_DOCKER_MIRRORS` / `DOCKER_MIRRORS` 里那 5 个源是 v0.1.12 定的，之后没再复查。这次在 NAS 出口上把 21 个源实打实测了一遍，判据用「hello-world 的清单能不能拿到」：

| 源 | `/v2/` | 清单 | 结论 |
|---|---|---|---|
| `docker.1panel.live` | 200 | 200 / 1609B | 可用，直出 OCI index |
| `docker.adysec.com` | **000 超时** | 200 / 1609B | 可用，但 `/v2/` 探不出来 |
| `docker.imgdb.de` | **000 超时** | 200 / 975B | 时好时坏，最终移除（见下） |
| `docker.1ms.run` | 401 | 401 | 需 token，上游常 `toomanyrequests` |
| `docker.m.daocloud.io` | 401 | 401 | 需 token |
| `hub.rat.dev` | 302 | 302 | **假活**，跳到网页 |
| `fresno.xyz` / `dockerpull.org` / `docker.hpcloud.cloud` 等 | 000 | — | 死 |

原列表里的 `fresno.xyz`、`dockerhub.anzu.vip`（530）、`docker.xuanyuan.me`（403）已死；`hub.rat.dev` 的 302 是跳网页，写进 `daemon.json` 后 `docker pull` 会一直失败。

**真正的问题在判据上**：原来探 `https://<源>/v2/`，认 `200|401|302|403`。这套判据同时犯了两个错——把 `/v2/` 超时的 `adysec` / `imgdb.de` 当坏站刷掉，又把 302 假活的 `hub.rat.dev` 留下。只换列表不改判据，等于没改。

三处判据统一改成直接要清单：

```bash
curl -s -o /dev/null -w '%{http_code}' \
  -H "Accept: ${GBOX_MIRROR_ACCEPT}" \
  --connect-timeout 4 --max-time 10 \
  "https://${源}/v2/library/hello-world/manifests/latest"
```

只认 `200`（直接给清单）和 `401`（要 token，docker 客户端自己会走完这套流程）。`302`（跳网页）、`403`、`404`、`000` 一律剔除。`Accept` 头一次声明 docker v2 / OCI index / manifest list 三种类型，免得源按默认类型回 404 被误判。

涉及 `install.sh` 的 `DOCKER_MIRRORS` + `setup_docker_mirrors()`、`scripts/xy_ailg.sh` 的 `GBOX_DOCKER_MIRRORS` + `fix_docker()` + `choose_mirrors()`，两处常量要一起改（注释里已互相提醒）。

二关验证没动，仍是 `docker pull hello-world`（`fix_docker` 用 `timeout 120`，`choose_mirrors` 凑够 2 个即停）——清单能拿到不代表真能拉下来，这一层不能省。

验证：新判据在 NAS 上对 5 个源全过（1panel.live 3.40s / adysec.com 4.19s / imgdb.de 4.06s / 1ms.run 0.95s / daocloud 1.32s）。同一轮里旧判据也碰巧全过了——`adysec` / `imgdb.de` 的 `/v2/` 这次回了 200，说明那次 000 是瞬时超时，**只探 `/v2/` 本来就不稳**，这反而印证了换判据的必要性。

### 定了顺序，并删掉 `docker.imgdb.de`

列表不只是「哪些源」，还有**顺序**。daemon 和 `docker_pull()` 都是一条条往下试，所以失败一次的代价很重要：

| 源 | 建连 | 失败耗时 |
|---|---|---|
| `docker.1panel.live` | 0.21s | — |
| `docker.adysec.com` | 0.50s | — |
| `docker.m.daocloud.io` | 0.04s | 0.1s 级 |
| `docker.1ms.run` | 0.19s | 0.4s 级 |
| `docker.imgdb.de` | 建连就失败 | **6~15s** |

`imgdb.de` 连测三次是 `000/15.0s`、`000/6.0s`、`200/7.1s`——不是死站，是慢站加经常建连失败。原来的顺序把它放在第 3 位，等于把最贵的那个失败点摆在最前面三分之一：前面两个一旦挂掉，用户要白等 6~15 秒才轮到下一个。

最终列表（4 个，按「失败越快越靠前」）：

```
docker.1panel.live
docker.adysec.com
docker.1ms.run
docker.m.daocloud.io
```

`imgdb.de` 直接删掉：它的成功率不比前两个强，失败代价却是最大的，留着只会在最坏情况下多拖十几秒。

另外记一个环境事实：**飞牛 NAS 会自己接管 `/etc/docker/daemon.json`**。实测写入后 15 秒，系统会在 `registry-mirrors` 末尾追加 `docker.fnnas.com` 和 `registry.hub.docker.com`（只追加、不清空，`data-root`/`live-restore` 都保留，我们写的顺序也保持在前面）。也就是说这个文件是「脚本写前 N 条 + 系统补后 2 条」的共存状态，不是独占。系统升级时仍有被整体覆盖的可能。

### 顺手复查了一遍「判死的那些源」

新列表定下来之后，用同一套新判据把之前判死的 15 个源又跑了一遍，顺便验一下判据本身靠不靠谱：

- **13 个确实仍死**：`fresno.xyz`、`dockerhub.anzu.vip`、`docker.xuanyuan.me`、`dockerpull.org`、`docker.1panel.dev`、`docker.hpcloud.cloud`、`hub.fast360.xyz`、`docker.chenby.cn`、`docker.rainbond.cc`、`docker.udayun.com`、`docker.nju.edu.cn`（403）、`dockerpull.com`、`hub.rat.dev`（仍是 302）
- **2 个这次回了 401**：`docker.1panel.top`、`docker.amingg.com`（之前测是 `000` 超时）。看着像漏网，于是直接 `docker pull` 这两个源的 `hello-world` 做了真拉取验证——两个都在 5.6~13.4 秒后失败，报的是 `toomanyrequests: You have reached your unauthenticated pull rate limit`，也就是 **Docker Hub 免费层的未认证限流**，不是源本身坏。

结论：这两个的性质和 `docker.1ms.run` 一样——**能连上、要 token、上游常限流**，属于「半活」，没加进列表（列表里已经有 5 个，`1panel.live` 是唯一验证过能拉 405 MB 的）。

顺带说明一个方法论：**清单探测能证明「站是活的」，不能证明「真能拉下来」**。所以脚本里的二关 `docker pull hello-world` 不能省——`1panel.top` 和 `amingg.com` 就是清单 401 通过、真拉才暴露出限流的例子。

> 注意：这一版只改了脚本里的源列表。NAS 上已有的 `daemon.json`（`registry-mirrors` 仍是 `1ms.run` / `hub.rat.dev` / `fresno.xyz` / `adysec.com` / `anzu.vip`）和 `/data/docker_mirrors.txt`（仍是前两个）要跑一次脚本或手工改才会跟上。

### 播放链路实测：入口是 2345，不是 6908

拿两条真实影片在内网跑了一遍完整取流，走的是客户端实际入口 `127.0.0.1:2345`（Emby2Alist 反代 6908）：

| 指标 | 舞魂 1080p mp4 | 纸老虎 2160p DV/HDR mkv |
|---|---|---|
| `POST /Items/{id}/PlaybackInfo` | 0.00s | 0.00s |
| `stream` → 302（首次） | 6.24s | 6.28s |
| `stream` → 302（二次） | 0.0038s | 0.0042s |
| 115 CDN 拉 10MB | TTFB 0.29s / 3.40 MB/s | TTFB 0.49s / 4.80 MB/s |

- `DirectPlay` / `DirectStream` 均为 True，mp4 与 mkv 都直出，没有转码
- 302 落点是 `cdnfhnfile.115cdn.net/{sha1}/{文件名}`，CDN 直链、不经局域网代理，`no_proxy` 补丁按预期生效
- 那 6 秒是每部片子**第一次**向 115 换直链的成本，同一部第二次就是毫秒级；跟扩展名、跟 URL 写法都无关

**同时确认一个容易被误解的点**：把 `stream` 请求直接打到 `6908`（Emby 本体）会稳定返回 `500` + 18 字节 `ServiceUnavailable`。原因是 Emby 无法把 `http://` 形态的 MediaSource 当本地文件往外流式输出，必须由前面的 Emby2Alist 接手，把它翻成 302 丢给 CDN。所以客户端填的服务器地址必须是 **2345**，6908 只当后端用。主菜单第 9 项「屏蔽 Emby 6908 端口」就是为了不让客户端自动发现跳过去——不屏蔽的话播放会莫名其妙地坏掉，而日志里只有一句 `ServiceUnavailable`。

### update_url.sh 的加固，原本只活在这一台 NAS 上

`/usr/bin/update_url.sh` 是容器里负责 nginx 模板注入的脚本（4567 面板点「更新外网地址」最后跑的就是它）。上游版本三个地方会静默失败：

- 模板包路径写死 `/var/lib/http.d.okvX.zip`，上游一换版本号就对不上，而且是静默的
- 解压、拷贝失败都不 `exit`，脚本照样往下走
- `nginx -s reload` 前不校验，模板坏了直接把 nginx 带崩

这台 NAS 早就换成加固版了（`md5 3e7559e7…`），但**加固版从来没进仓库**——`xy_ailg.sh` 和 `install.sh` 里 `update_url` 出现 0 次，`okv`、`externalUrl.js` 也是 0 次。后果是：换一台机器装、或者这台重装，跑的都是上游原版，那三个坑原样复现。配套的 `restore_update_url.sh` 又是个手工步骤，容器一重建就得记得跑一次，忘了就回退成原版。

v0.1.20 起收进 `xy_ailg.sh`：新增 `deploy_update_url_fixed()`，用 quoted heredoc 内嵌加固版全文，`docker cp` 到容器 `/usr/bin/update_url.sh` 后 `chmod 755`。主安装流程与临时镜像安装两条路径都在 `patch_entrypoint_noproxy` 之后调用，容器重建后自动重投；幂等靠 md5 比对，一致就跳过。宿主侧原来那份 `update_url.sh.fixed` / `restore_update_url.sh` 至此不再需要。

> 验证：内嵌内容抽出后 `bash -n` 通过，且与线上 `/usr/bin/update_url.sh` 逐字节一致（`md5 3e7559e77ff35c5b3eb6cb0599008839`，只有 heredoc 强制的末尾换行差异，`2041` 对 `2040` 字节）。

### 验证

`bash -n` 四个脚本全过、`py_compile` 通过、5 个脚本的 `# EOF:` 标记仍在（新版安装器的校验依赖它）。每条都有对应用例：

- **H3**：四个场景（正常文件 / 空文件 / 只有本脚本那行 / 文件不存在）逐一跑过
- **`drop_mount_line`**：5 个用例（多 img 只删自己、只剩一行删完变空、无匹配内容不变、文件不存在、单引号写法）
- **tmpfs**：bind / tmpfs / 命名卷三种挂载重建结果正确
- **M9 版本判定**：9 个版本号输入，4.9.x 适用、4.10+ 不适用、空值按 4.9；版本提取用真实日志格式（含 BOM）试过三种文件
- **M8 就绪判定**：本地起 HTTP 服务模拟 200 / 503 / 端口无监听三种对端，判定分别为 ready / 不 ready / 不 ready
- **按 b 返回**：`gbx_sub` / `gbx_run_module` × 取消 / 正常 / 失败 五个组合逐一验证
- **L3**：格式串占位符 5 个 / 参数 5 个
- **L6**：`return 7` 的对照实验，新写法保住 7
- **L7**：计数器证明旧写法跑 2 次、新写法 1 次
- **L10**：BOM 文件首字节 `efbbbf` → `23212f`（`#!/`）
- **L12**：两个 PID 并行，目录互不干扰，cleanup 只删自己的
- **L14**：10 条 cron 用例
- **L15**：9 条 URL 用例
- **L16**：`20s` / ` 30 ` / `-5` / 未设 四种输入；`_ask_bool` 六种当前值类型
- **`no_proxy` 补丁**：真机跑过替换 → restart → 读 `alist` 进程 `/proc/<pid>/environ` 确认 `no_proxy=*.aliyundrive.com,*.115.com,*.115cdn.net`；幂等分支、找不到 `no_proxy` 行时的降级分支各自验证

脚本合计 6 个文件、10395 行、约 430 KB。

---

## v0.1.19

第二批：Emby 优化项的字段名、播放器补丁的幂等、去掉 eval，以及中危里会真出事的几条。

### 三个「写了等于没写」

**1. 第 6 项字段名不存在：`VacuumDatabaseOnShutdown` → `VacuumDatabaseOnStartup`**

在真实 system.xml 里实测：`VacuumDatabaseOnShutdown` 一个字符都没有，真实字段是 `VacuumDatabaseOnStartup`（当前值 `false`）。Emby 只在**启动时** VACUUM，没有「关机整理」这回事。

原来这条是永久性失效：读不到值 → 界面永远显示「未配置 → 移出」→ 勾选确认 → sed 找不到标签静默跳过 → 重启后还是「未配置」。从上线那天起就是死代码。

同时 label 从「关机全量优化」改成「启动全量整理」，说明改为「Emby 只在启动时做 VACUUM，库越大启动越慢，重启后第一次播放要等」。

**2. 第 4 项改错字段：`IsBehindProxy` → `ProxyHeaderMode`**

`IsBehindProxy` 只影响 `RequireHttps` 的重定向判断，**不改客户端 IP**。真开关是 `ProxyHeaderMode`（枚举 `None` / `LanAddressesOnly` / `RemoteAddressesOnly` / `AllAddresses`），4.9 默认 `RemoteAddressesOnly`。

同机反代时 socket IP 是 127.0.0.1，默认值会直接丢弃 `X-Forwarded-For` —— 所有外网客户端被认成同一个本地 IP，远程码率/并发策略误判，可能被限速或被迫转码。

现在这项写 `ProxyHeaderMode=AllAddresses`，界面上按中文显示（全部地址 / 仅远程地址 / 仅局域网地址 / 不信任代理头）。

**3. 字段不存在时只替换不插入**

写入用的 sed 只能改已存在的标签，新装 system.xml 缺某个冷门字段时「写入成功」但值没变。现在标签不存在就插到 `</ServerConfiguration>` 前，插完回读校验一次。

### 播放器补丁的两个坑

**4. 重复执行会叠两层，备份还被污染**

- 注入前不检查是否已注入 → 每跑一次就在 `</body>` 前多一个 `<script>`
- 备份无条件 `cp` → 第二次把「已注入」的版本备份进去，之后再按 `r` 恢复出来的是打过补丁的版本，恢复功能形同虚设

现在注入前 `grep -q externalPlayer.js` 判重，备份改 `[ -f bak ] || cp` 只做一次。

顺带修了恢复分支的一个硬伤：`if [ -f "${INDEX_FILE}.bak" ]` 是在**宿主机**判断容器内的文件，永远为假 —— 恢复从来没走过备份分支，一直是 sed 删除注入行。改成 `docker exec ... [ -f ]`。

**5. index.html 找到多个时后面必然失败**

`find /system /app /opt -name index.html` 命中多条会输出多行，`INDEX_DIR=$(dirname ...)` 跟着变成多行，`docker cp` 一定失败。现在优先取 `dashboard-ui` 那份。

### 去掉 eval

**6. 两处重构容器都用 `eval "$run_cmd"` 拼字符串**

挂载路径或环境变量里出现空格、引号、`$()` 时，轻则参数被拆坏（静默少挂载、少环境变量），重则后半句被当命令在宿主执行。现在全部改成数组 `cmd+=(-v "$source:$dest")` 后 `"${cmd[@]}"` 执行。

实测含空格路径 `/vol6/video with space:/strm` 完整保留，参数逐项分离。

另外发现无 jq 分支的读取是覆盖赋值（`mounts="$line"`），一个容器有多个挂载/环境变量时只留下最后一个——改成数组追加。

### 中危里会真出事的几条

| 编号 | 问题 | 后果 |
|---|---|---|
| M19 | `cleanup_invalid_loops` 在 `smart_bind_loop_device` 里无参调用 | 保护列表为空，`.loop` 状态文件一丢，正在播放的 img 会被 `umount -l` + `losetup -d` 摘掉 |
| M18 | `echo ... \| while` 里累加 `cleaned_count` | 子 shell 里累加，父 shell 恒为 0，清理成功也报「未发现无效 loop」 |
| M1 | 容器列表用 `"$name $dir"` 拼接再 `awk` 切回 | 配置目录含空格被截断，截断值会一路传到 `rm -rf` 和 `docker -v` |
| M5 | `cd "${GBOX_TMP}/data"` 不判结果就 `rm -rf data/*` | 进不去目录时在错误位置删文件 |
| M14 | `[ "${img_select}" -gt 0 ]` 直接比较 | 非数字输入报错，EOF 时死循环 |
| M21 | `read` 不判 EOF | 无 tty / cron 下 `clear`+`printf` 高速刷屏，CPU 打满 |
| M13 | `mount \| grep $media_dir && umount $media_dir` 未加引号 | 路径含空格时卸载到别的挂载点 |
| M2 | `[ ! -d "$host_path" ]` | 拒绝合法单文件挂载，并丢弃全部自定义挂载 |
| M4 | jq 中间文件写在当前目录 | 只读目录下静默失败并误报「拉取失败」 |
| M15 | `local auto_images=($(...))` | 未加引号按空格拆分路径，同时吞掉函数返回码 |
| M6 | `get_config_path >/dev/null 2>&1` | 把交互提示一起吞掉，用户面对「卡住」 |

另外把「Emby 建议优化」改完后的等待从 `sleep 5` 换成端口轮询：原来只等 `system.xml` 存在（它本来就在，等于没等），大库 Emby 要 30~90 秒才响应 HTTP，用户此刻点播放会以为「还是很慢」。现在最多等 120 秒，超时会明确告知。（v0.1.20 又把这层判定从「端口通」收紧为「HTTP 200」）

### 顺手清的

`Cyan` 颜色变量从来没定义过（两处提示会打出空串）；`auto_images_count` 未定义，提示显示「请输入 0-」。都是显示层的小洞。

### 没动的

低危里还有几条属于「不干净但不出事」的（BSD 的 `sed` 不支持 `\x` BOM 处理、GitHub 加速站探测只看 HTTP 码不看内容、并发 `install.sh` 落点冲突等），不影响功能，暂时留着。

---

## v0.1.18

外部审计把仓库过了一遍（12 高危 / 21 中危 / 15 低危，另确认 19 条误报）。这一版只修「不改就会毁东西」和「改了等于没改」的那批，不动任何交互流程。

### 四条会导致数据丢失或脚本自杀的

**1. `restore_single_container()` 定义在 `return 0` 之后，等于从未注册**（`xy_utils.sh`）

bash 的函数定义是运行时命令，`return` 之后的定义不会执行。3 处调用全部 `command not found`，`restored_count` 恒为 0，函数末尾还会 `rm -f "$containers_file"` 把配置清单删掉。

只有没装 jq 的机器会走 `restore_containers_simple` 这条分支，所以问题一直没暴露——那些机器点「更新镜像」的结果是：旧容器被删、配置清单被清空、无法恢复，只能重装。

现在把函数体整体前移到 `restore_containers_simple()` 的第一个语句。

**2. `docker wait` 的退出码取错，解压失败被报成「处理成功」**（`xy_utils.sh`）

```bash
docker wait $running_container_id >/dev/null 2>&1
extract_status=$?
```

`docker wait` 自身的退出码是 0（"成功等到容器结束"），容器真实退出码走标准输出，被 `>/dev/null` 扔掉了。磁盘满、断流、404，`extract_status` 照样是 0 → 打印「√ 处理成功」→ 上层 `rm -f` 删掉下载缓存。

结果是一份解压到一半的 `/dist/xiaoya`，`config.mp4` 半截会让 Emby 起不来，而源文件已经没了。

现在取标准输出、判空、失败时打印容器尾部 30 行日志，把问题留给下一次重试而不是静默吞掉。

**3. `wait_gbox_start` 用 `kill -USR1 $$` 把自己杀掉**（`xy_utils.sh`）

全仓库没有任何 USR1/USR2 的 trap，管道子 shell 里的 `$$` 仍是主脚本 PID。信号默认动作是终止进程——所以「G-Box 启动成功！」打印出来的下一秒，脚本自己就没了，后面的 `docker inspect`、`docker network connect`、写 `emby_server.txt` 全部不执行。

`emby_close_6908_port` 改完 emby 会重启 g-box，必经此处。

现在改成轮询日志文件，不再依赖任何信号。

**4. 重建 g-box 时 `-v` 前缀丢失，带 `:ro` 的挂载直接把安装打挂**（`xy_ailg.sh`）

```bash
mount_str="-v $host_path:$container_path"
[[ -n "$mount_opts" ]] && mount_str="$host_path:$container_path:$mount_opts"   # -v 没了
```

用户输入 `/vol6/video:/strm:ro` 时，这个字符串会被 docker 当成镜像名。而旧 g-box 已经在前面被 `rm -f` —— 安装彻底失败，容器也没了。

### 三条静默失效的

**5. 下载校验能在文件头就通过，截断脚本会被 `bash` 执行**（`install.sh`）

原来每个文件只 `grep` 一个标志字符串，而这些标志的位置分别是：`xy_utils.sh` 3.3%、`xy_sync.sh` 5.3%、`gbox_panel.py` 2.3%、`share_resources.sh` 1.3%。**下到前 4KB 就能通过校验**，一个被截断的脚本会被 `chmod +x` 然后 `bash xy_ailg.sh`，`source` 到一半函数缺失，跑到建容器才崩——比一开始就报错更坏。

现在三道关：

| 关卡 | 作用 |
|---|---|
| `curl -f` | 4xx/5xx 直接失败，不再把错误页当脚本执行 |
| 退出码落盘 `.rc` | 后台子 shell 拿不到 `$?`，靠文件判断超时/断流 |
| 每个脚本末行 `# EOF:<文件名>` | 截断文件、劫持页、CDN 旧版缓存全部过不了 |

**6. 用上一轮的文件名删掉刚下好的清单**（`share_resources.sh`）

`local file_name` 写在 `if` 分支里，未选中的轮次不会重新赋值，`else` 分支拿的是上一轮的值——正好把上一轮刚下好的那份删掉，日志还显示「成功下载」。

**7. `docker run` 失败也报「安装成功」**（`xy_sync.sh`）

镜像路径错、端口冲突、同名残留时 `docker run` 失败仍打印成功；而旧容器已经在前面 `rm -f` 了。现在判返回值，失败直接报错并列出残留容器。

### 两处「写了等于没写」

**8. `fuck_cors` 的 sed 模式被外层双引号吃掉**（`xy_ailg.sh`）

```bash
sh -c "... sed -i 's/mediaSource\.IsRemote&&"DirectPlay"===...'"
```

内层 `"DirectPlay"` 会终止外层双引号，实际传给 sed 的模式是 `...IsRemote&&DirectPlay===playMethod?null:anonymous` —— 少了引号，永远匹配不到，CORS 补丁一直是 no-op。现在改成 `\"`，顺带把备份改成 `[ -f ] || cp`，重复执行不会把打过补丁的文件备份进去。

**9. 关闭 6908 时不校验改写结果就删容器**（`xy_utils.sh`）

`sed` 找不到匹配同样返回 0。模板没改成功也照样 `docker rm --force` emby，再用原样模板重建——6908 依旧开着、`only_for_emby` 也没接上，用户以为功能生效了。

现在删容器前逐项校验模板（必须有 `only_for_emby`、必须没有 `6908:6908`、`xiaoya.host` 必须已改写），任一项不过就中止，Emby 一行不动。同时加了回滚点：先把原容器改名挪开而不是直接删，新容器起来后才清理；新容器创建失败就把旧的改回来启动。

### 没改的

审计里 19 条确认误报（`INFO/ERROR/WARN` 变量与函数同名、`${var:?}` 已覆盖空值删除等），一条没动。Unraid 相关的高危（`/boot/config/go` 被清空）留到下一版——飞牛用户走不到那条路。

---

## v0.1.17

初始化这段整个理了一遍。原来 `bash install.sh` 到看见菜单，最坏四五分钟，而且大头花在跟脚本下载毫无关系的事情上；现在十秒左右。

### 最大的问题：顺序反了

Docker Hub 不通时会走 `setup_docker_mirrors`，它要对每个候选镜像站做一次真实 `docker pull hello-world` 验证，最多试 3 个、每个 `timeout 60`——**最坏 180 秒，而这 180 秒排在下载脚本之前**。

可 Docker 镜像源只影响后面装 Emby 时拉镜像，脚本本身是从 GitHub 下的，两条通道根本不相干。结果就是你只想装个脚本，它先花三分钟调 Docker 拉取。

现在改成：探测 → 选加速站 → 并行下载脚本 → **脚本到手之后**再配镜像源。菜单 10 秒内就能出来，镜像源慢也不影响使用。

### 下载改成并行

原来 5 个文件串行，每个文件各自从头轮询 4 个源，最坏 `5 × (15s connect)`；`--max-time 180` 配 `--speed-limit 2048` 更狠——2 KB/s 卡满 180 秒才算失败。

现在：

| 改动 | 原来 | 现在 |
|---|---|---|
| 下载方式 | 5 个文件串行 | 5 个文件并行，一行汇总进度 |
| 换源粒度 | 每个文件各自轮询全部源 | 整轮换源：一轮下完，失败的整体换下一个源 |
| 超时 | 一律 180 秒 | 按大小给：主脚本 150s、工具 120s、其余 45s |
| 低速判死 | 2 KB/s 持续 30s | 8 KB/s 持续 20s |

实测 5 个文件（约 360 KB）从 **1 秒** 内全部落盘。

### 探测瘦身

- Docker Hub：原来 2 次 × 9 秒，改 1 次 6 秒
- GitHub：原来 3 次 × 12 秒、要两连成，改 2 次 × 10 秒、一次成即认
- 加速站比吞吐：64 KB 的 `--max-time` 从 15 秒收到 8 秒——8 秒拉不完 64 KB 就是低于 8 KB/s，本来就该淘汰，给 15 秒只会让一个卡住的站拖满整轮并行

### 加速站换血

原来的 3 个里 `github.tbedu.top` 已经完全不通（0 字节），等于每次白测一轮。挨个拉完整 194 KB 测三遍后重排：

| 站 | 成功率 | 平均速度 |
|---|---|---|
| `gh-proxy.com` | 3/3 | 130 KB/s |
| `ghfast.top` | 3/3 | 78 KB/s |
| `hk.gh-proxy.com` | 3/3 | 55 KB/s |
| `tvv.tw` | 3/3 | 48 KB/s |
| `ghproxy.net` | 3/3 | 32 KB/s |

淘汰的：`github.tbedu.top`（0 字节）、`ghproxy.cfd`（返回 77 KB 的 HTML 劫持页，看着像成功其实是错误页）、`ghproxy.link`（1.5 KB 错误页）、`gh.con.sh`（48 字节）、`ghps.cc` / `gh.llkk.cc` / `github.moeyy.xyz`（503）。

> 只验证 HTTP 200 是不够的：`ghproxy.cfd` 回 200、有速度、Range 请求也正常，但内容是 HTML。所以下载完还要过内容校验（`grep fuck_docker` 之类），这一层原来就有，现在保留。

### 顺手修了一个一直报错的 bug

`XY_INSTALL_BASE` 这条路以前是坏的：启动主程序时用字符串展开传环境变量前缀——

```bash
_ghp_env="gh_proxy=https://"
...
$_ghp_env bash xy_ailg.sh     # bash 把它当命令名，报 No such file or directory
```

bash 的 `name=value` 前缀必须字面出现，变量展开后不会重新解析成赋值。改成 `env` + 数组：

```bash
env GBOX_NET_READY=1 ... "${_ghp_env[@]}" bash xy_ailg.sh
```

只要 `GH_PROXY_VALUE` 非空就会踩到，也就是所有走加速站的情况。

### 局域网代理也参与下载

机器上已经有能翻的代理（Clash / v2ray / v2raya），就没必要再去赌公共加速站。现在安装器会自己找代理：

1. `GBOX_LAN_PROXY` 环境变量
2. 当前 shell 的 `http_proxy` / `https_proxy`
3. 已装 G-Box 的 `<配置目录>/proxy.txt`（`/vol1/1000/xiaoya/gbox/proxy.txt` 等几个常见位置）

找到就作为第 7 个候选，和直连 + 5 个加速站一起比吞吐，谁快用谁。

实测这条路的差距：同一条 `raw.githubusercontent.com` 请求，走代理 **0.595s**，裸连 **8.58s**。

#### 踩到的坑：`no_proxy` 会让 `-x` 静默失效

第一版给代理分支只传了 `-x`，结果一个**根本不存在的代理**（`127.0.0.1:1`）被测出 157 KB/s 并当选。原因是宿主环境的 `no_proxy` 里含 `127.0.0.1`，curl 看到就直接跳过 `-x` 指定的代理去裸连了——测的其实是直连速度。

现在分两条互不干扰的路径：

```bash
# 走代理：清空 no_proxy 环境变量，确保真的走
no_proxy= NO_PROXY= curl ... -x "$px" "$url"

# 直连：显式 --noproxy '*'，不让宿主代理变量污染结论
curl ... --noproxy '*' "$url"
```

> 顺带试过 `--noproxy ''` 想达到同样效果，不行——直接 `000` 失败。必须用环境变量置空。

### 下载全失败时给了条退路

原来只说"请检查网络后重试"。现在会把 `XY_INSTALL_BASE` 的用法直接打出来，复制就能用。

---

## v0.1.16

两件事：把第 12 项的选择界面换成脚本里已有的那套勾选样式，再把 CoverArt 收进来。

### 界面改成和其他多选一致

原来是自己造的一套：序号直接切换、`a` 全选、`n` 清空、`q` 返回，四项指令记在提示行里，容易记混。脚本里 `share_resources.sh` 勾选 pikpak / 115 / 夸克本来就有成熟样式，直接对齐：

```
请选择您要优化的 Emby 参数：
-------------------------------
1) [✓] 数据库缓存        256 MB -> 1024 MB
      库比缓存大得多时反复回盘，列表每滚一屏都要读一次盘
2) [✓] 库连接数          12 条 -> 24 条
      媒体库多、并发查询会排队，加连接就是加并发窗口
...
5) [ ] 库监控延迟        300 秒   (已达标)
7) [✓] CoverArt 过期插件 过期 1430 次 -> 移出
8) [✓] 默认（只勾未达标的项）
9) [ ] 全选
0) 确认并重启 Emby
-------------------------------
提示: 输入数字(如1,2,3)切换选中状态，输入0确认并继续，q 取消
```

- 方括号 `[✓]` / `[ ]` 表示勾选位，跟分享资源那个界面同款
- 数字可用逗号分隔一次切多项（`1,3` 同时切 1 和 3）
- `8` 取默认、`9` 全选、`0` 确认
- 每项下方加一行灰字说明，讲清楚为什么调它——原来只有名字和数值，不知道为什么

### 第 7 项：CoverArt 过期插件

这个不归 `system.xml` 管，是 `plugins/CoverArt.dll` 这个文件，所以单走一条分支：检测 dll 在不在 + 日志里 `CoverArt is expired` 出现几次，执行时 `mv` 到 `plugins_disabled/`，最后跟其他项一起只重启一次。

状态三种：`过期 N 次 -> 移出`、`未安装 (已达标)`、`在用 (已达标)`。后两种灰显、不可勾。

放进来是因为它恰好是图片慢的头号原因——过期插件每请求一张图就报一次错，实测日志刷了 1430 条。既然这个菜单就是治图片慢的，只跑一处就该把出图这条路清干净。

巡检 `[1/5]` **保持原样没动**。两边都是"dll 在且日志有报错才动"，跑过一处后另一处自动判为已达标跳过，不会互相覆盖。

### 顺手

- 执行时 `WRITE_OK` 这类内部输出不再漏到屏幕上
- 读不到输入时直接退出，不再空转刷屏
- 界面里的说明文案不写死单机数值（3.8G / 85 个库），换台机器不会误导

---

## v0.1.15

新增：**Emby 建议优化**（X 菜单第 12 项）。把 6 个真正拖慢 Emby 响应的参数摊在同一屏，勾选后一次写入、备份、重启。

### 起因：一个 3.8 GB 的库配了 256 MB 缓存

排查 Emby 图片加载慢时发现，`library.db` 已经长到 **3.8 GB**，而 `DatabaseCacheSizeMB` 还停在 **256**。列表每滚一屏，都要从 3.8 G 的库里重新读页。同一次排查还挖出两处：

| 现象 | 实测 |
|---|---|
| 缩略图缓存空心 | `resized-images` 只有 **16 个文件 / 14.2 MB**，元数据却有 3.0 GB |
| `IsBehindProxy` = false | 实际在 Lucky 反代后面，Emby 把**所有客户端认成同一个 IP**（远程限制、并发判断、设备和进度识别都会失真） |

`CoverArt` 过期那条（日志刷了 1430 遍）巡检本来就会处理，实测 23:27:37 已移入 `plugins_disabled/`，重启后报错归零。不在本次改动范围。

### 6 项和建议值

| 项 | 建议值 | 依据 |
|---|---|---|
| `DatabaseCacheSizeMB` | 按内存分档，≥12G 给 1024 | 3.8 G 的库配 256 M，反复读盘 |
| `MaxLibraryDbConnections` | 每核 6 个，内存每 G 3 个封顶，钳 12~48 | 85 个媒体库并发查询会排队 |
| `EnableSqLiteMmio` | true | NVMe 阵列上 mmap 比普通 read 快 |
| `IsBehindProxy` | true | 走反代不设会认错客户端 IP |
| `LibraryMonitorDelaySeconds` | 300 | 爬虫高频写盘时反复触发库刷新 |
| `VacuumDatabaseOnShutdown` | false | 3.8 G 库每次关机全量 vacuum，拖慢关机 |

交互是勾选式的：每项显示 `当前值 → 建议值` 和 `[已优化]/[待优化]`，序号切换勾选、`0` 执行、`a` 全选、`n` 清空。已达标项默认不勾，也不允许再勾。

执行时做三件事：宿主留一份 `system.xml.bak_<时间戳>`、容器内再留一份、写完后自动 `docker restart` 并逐项复核，复核结果逐行打勾。

### 顺手修了一个方向相反的坑

巡检的第 4 项原本是「**大于** 256 就压回 256、大于 12 就压回 12」——那是给小内存盒子兜底的做法。新的优化模块又想把值往上调，两边各写各的数，**谁后跑谁赢**，来回横跳。

现在抽成公共函数 `gbox_emby_db_targets`，只算一次：

- 缓存：按 `MemTotal` 分档 —— ≥12 G 给 1024，6~12 G 给 512，3~6 G 给 384，其余 256
- 连接数：`min(核数 × 6, 内存GB × 3)`，钳在 12~48

巡检的判定改成「**低于目标才上抬，高于目标不动**」，两边同一个数，不会再打架。16 G / 4 核算出来是 **1024 / 24**。

> 要改强度只动两行（`cores * 6` 和 `mem_mb / 1024 * 3`），代码里已经标了 `可调处`。
> 连接数没开到 100+：SQLite 的页缓存是每连接一份，超过物理并发度后只会增加锁竞争。4 核 24 是"每核 6 条"这条线的上沿，也是 Emby 默认 12 的两倍。

### 巡检文案也跟着变了

原来写死 `-> 256`，现在是动态的：`DatabaseCacheSizeMB: 256 -> 1024（低于本机推荐值，将上调）`。

---

## v0.1.14

新增：**4567 面板一键配置**。装完 G-Box 不用再开网页手工填表——115 账号、高级设置里的那些开关、Emby/Alist 外网地址，脚本里一次配完，然后自动重启让它生效。

### 先解决"为什么不能直接改数据库"

翻了一圈，面板的全部配置都压在 `/data/atv.mv.db` 里（H2 数据库，48 MB，和影片库同一个库），115 cookie 也是明文躺在 `DRIVER_ACCOUNT` 表的 `COOKIE` 列里。

但**不能从外面直接写**：面板进程（`cn.har01d.alist_tvbox.AListApplication`）启动时就以独占方式占着这个库，H2 内嵌模式不允许第二个写入者，强行写要么锁冲突要么把库写坏。所以只能**只读**（`gbox_cfg.sh` 就是这么干的：拷副本再查）。

### 走面板自己的 API

真正干净的入口是面板的 HTTP 接口。从 `static/assets/index-db*.js`（1.7 MB 压缩后的前端）里把调用链扒出来了：

| 干什么 | 接口 | 说明 |
|---|---|---|
| 登录 | `POST /api/accounts/login` | 返回 `{token}` |
| 鉴权 | 请求头 **`X-ACCESS-TOKEN: <token>`** | 不是 `Authorization: Bearer`，这也是之前一律 403 的原因 |
| 读配置 | `GET /api/settings` | 返回扁平的 `{name: value}` |
| 写配置 | `POST /api/settings` | body `{name, value}`，**只收 JSON**，form 会 415 |
| 账号列表 | `GET /api/pan/accounts` | camelCase 字段 |
| 保存账号 | `POST /api/pan/accounts`（新建）/ `/<id>`（更新） | 115 的 `type` 是 `PAN115` |
| 外网地址 | `POST /api/update-url` + `POST /api/run-script` | 两步：先写 `/data/*url.txt`，再跑 `/usr/bin/update_url.sh` 刷新 |
| 重启 | `POST /api/settings/restart-gbox` | |

### 界面标签 ↔ 真实字段名（从压缩 js 里逐个挖出来的）

这块最容易踩坑，好几个字段名和中文标签**完全对不上**：

| 面板上的标签 | 实际 name |
|---|---|
| 清理115[我的接收]目录 | `delete115Folder` |
| 115清理安全密码 | **`cleanPassword`**（不是 `delete_code_115`，那个是另一套旧字段） |
| 开启阿里快传115 | `ali_to_115` |
| 开启重启自动更新 | **`auto_update`** |
| 网盘文件删除延时 | `delete_delay_time` |
| 速装Emby内存自动清理 | `emby_memory_auto_clean` |
| 内存阀值(MB) | `emby_memory_threshold_mb` |
| 监控间隔(分钟) | `emby_memory_check_interval_min` |
| 订阅替换阿里token地址 | `replace_ali_token` |
| 订阅域名支持HTTPS | `enable_https` |
| 开启调试日志 | `debug_log` |
| 开启AList调试模式 | `alist_debug` |

`auto_update` 和 `delete_delay_time` 这两项**在你现在的库里根本不存在**（SETTING 表 42 项里没有）。这是正常的：`POST /api/settings` 对不存在的 name 会直接新建，不需要先建表。

顺带把 v0.1.12 埋的一个问题也解释清楚了——`delete_delay_time` 就是"网盘文件删除延时"，之前装大镜像时提示"在 4567 高级设置里把它设成 2 或 3 秒"，现在脚本能直接设了。

### 新增两个东西

**`scripts/gbox_panel.py`** —— 纯标准库（urllib），不依赖 curl / requests：

```
gbox_panel.py status                      面板通不通
gbox_panel.py get [KEY ...]               读配置
gbox_panel.py set KEY=VALUE [...]         批量写
gbox_panel.py account                     看账号（cookie 脱敏）
gbox_panel.py url --emby U --alist U      外网地址
gbox_panel.py restart                     重启面板
gbox_panel.py wizard                      交互式一次配完
```

cookie 走 stdin 传入（`--cookie-stdin`），不会出现在 `ps` 的进程命令行里。

**主菜单第 3 项** —— 交互向导，每项都显示当前值，直接回车保持不动：

```
3、一键配置 4567 面板（115ck / 功能开关 / 外网地址）
```

流程：等 4567 就绪 → 登录 → 逐项问（115 cookie、主账号、走代理、四个开关、删除延时、内存三项、两个外网地址）→ 汇总确认 → 写入 → 问要不要立刻重启。

### 为什么这条路比"改库 + 重启"好

- 不用停容器，装完立刻能配
- 不碰 `atv.mv.db`，没有写坏库的风险
- 面板自己要做的副作用（比如改 `alist_debug` 后的重启标记）由面板自己处理，绕开写库不会漏
- 写错了再跑一遍就改回来，幂等

### 收尾环节：提示只出一次

同版本里另一件事。功能跑完时屏幕上会连冒两条提示，得按两次键才回到菜单：

```
小雅Emby爬虫G-Box专用版安装成功了！
按任意键返回主菜单                       <- 各函数老代码自己喊的
────────────────────────────────────
   b ＝ 返回主菜单      q ＝ 退出脚本     <- v0.1.13 的统一出口又弹一次
请选择（直接回车＝返回主菜单）：
```

### 两层是怎么叠出来的

v0.1.13 加了统一出口，但各函数内部自带的「按任意键返回主菜单」没跟着删。于是模块自己喊一次，`gbx_run_module` 再弹一次 b/q 框。卸载那条更夸张，能叠三层：`ailg_uninstall` → `user_selecto` → `gbx_run_module`。

### 出口只留一条

`gbx_end_prompt` 现在收两个参数：返回目的地、倒计时秒数。

| 情况 | 表现 |
|---|---|
| 成功 | `按任意键返回XXX（5 秒后自动返回）`，不按也会自己走 |
| 失败 | 停住等人按键，不自动跳过 |
| 想直接退 | 按 `q` 仍然退出脚本——但不写进提示，免得又把那个框搞回来 |

### 周边功能用完留在原地

`user_selecto` 的 11 项不再一律 `break` 出去：

- **1 卸载、2 挂载、5 播放器、6 爬虫、7 音乐、8 重解压、10 改容器、11 巡检**：执行完回周边菜单，能接着干下一件
- **3 扩容、4 fix_docker、9 关 6908**：保留 `break`。这三项有一次性副作用，做完该回主菜单看状态

### 清掉 22 处重复等待

`xy_ailg.sh` 9 处、`xy_utils.sh` 13 处，包括 `img_uninstall` 里那两段自带的「按任意键返回主菜单 + 按 q 退出」判断。现在全仓库「按任意键返回」只剩出口函数本身。

实测（打桩，无 docker）：成功路径 5011 ms 自动返回、按任意键 9 ms 立即返回、失败在 `timeout 4` 下不会被跳过、子模块 `exit 99` 正常上抛。

---

## v0.1.13

交互统一：**功能跑完不再把人踢出脚本**，一律停在 `b` 返回主菜单 / `q` 退出脚本。

### 问题

原来的写法是"一个功能一个坑"：每个功能结尾都直接 `main_menu` 重新递归进菜单，或者干脆 `exit` 结束整个进程。后果是——

- 装完 Emby 想顺手装个播放器，得从头再跑一遍脚本；
- 卸载菜单里按 `b` 想回上一级，实际是递归再套一层 `user_selecto`；
- 中途出错的那几十个 `exit 1`，直接把人踢出终端，前面的选择全白费。

### 方案

三件套，都写在 `main_menu()` 之前（约 3949 行起）：

1. `GBOX_EXIT_SIGNAL=99` —— 约定：模块内想"真的退出整个脚本"就用 `exit 99`，其余退出码一律当正常结束。
2. `gbx_run_module <函数名>` —— 把功能模块放进**子 shell** 跑。子 shell 一结束，模块里任何 `exit`（不管是 `exit 0` 还是 `exit 1`）都只终结这一次操作，带不走主流程；返回码是 99 才真正 `exit 0`。
3. `gbx_end_prompt` —— 统一出口，打印 `b ＝ 返回主菜单  q ＝ 退出脚本`，回车默认按 `b`。读不到 stdin（SSH 掉线）时直接退出，避免 EOF 后死循环。

`main_menu()` 同步改成 `while true` 循环，每轮重算三个容器状态再画菜单，三个分支用 `gbx_run_module` 包起来。

### 具体改了 17 处

| 类别 | 处数 | 改法 |
|---|---|---|
| 模块结尾 `main_menu`（"按任意键返回主菜单"后） | 3 | → `return 0` |
| `end_select` 的 b/q 分支 | 4 | `exit` → `exit ${GBOX_EXIT_SIGNAL}`、`main_menu` → `return 0` |
| 其余模块内 `main_menu` 调用 | 10 | → `return 0` |

其中两处值得单独说：

- **卸载菜单的 `b`**：原来 `clear; user_selecto; break`，等于每按一次 `b` 就往栈上压一层，按五遍就是五层嵌套菜单。改成 `return 0`，干净退回上一层。
- **`user_selecto()` 的 `q`**：原来 `exit 0`，在子 shell 里跑之后只退出子 shell，用户按 `q` 却回到主菜单。改成 `exit ${GBOX_EXIT_SIGNAL}`。

### 保持不变

- `share_resources.sh` 的资源菜单**原样保留**（pikpak / 115 / 夸克 三项），按你要求没有裁剪成只剩 115。
- 主脚本入口 `case $1 in *) fuck_docker; main_menu ;;` 不动——那是菜单的进门口，不在模块内。

### 验证

抽出 `gbx_end_prompt` / `gbx_run_module` 单独跑了 6 个场景：

| 场景 | 结果 |
|---|---|
| 模块正常 `return` + 按 `b` | 回主菜单 ✓ |
| 模块内 `exit 0` + 按 `b` | **不退出脚本**，回主菜单 ✓ |
| 模块内 `exit 1` + 回车（默认 b） | 回主菜单 ✓ |
| 模块内 `exit 99` | 直接退出整个脚本 ✓ |
| 出口按 `q` | 退出整个脚本 ✓ |
| 连按非法键 `x` `zz` 再 `b` | 挡下重问，`b` 生效 ✓ |

---

## v0.1.12

初始化阶段的体验优化，五项。核心结论先说：**你怀疑对了——GitHub 直连确实"能通但慢"，而原来的探测只判断通不通。**

### 1 · Docker 镜像源：10 个砍到 5 个，并行测速，凑够 2 个立刻停

选用的 5 个（按你给的顺序）：

```
docker.1ms.run
hub.rat.dev
fresno.xyz
docker.adysec.com
dockerhub.anzu.vip
```

原来两处都有 10~11 个源，而且 `xy_ailg.sh` 里的 `choose_mirrors()` 是**串行**跑的：每个源测 3 次 curl 再加一次 `docker pull hello-world`，最坏要 3 分钟以上。改成：

- 5 个源**并行**打 `/v2/`
- 按响应时间排序后做真实拉取验证，**凑够 2 个立刻 break**
- 写入 `docker_mirrors.txt`

顺带修了一个判据缺陷：原来只看 `time_total` 是不是大于 0，**完全不看 HTTP 状态码**——返回 503、404 的站也会被当成可用。现在只认 `200/401/302/403`（Docker Registry 活着时的正常响应），`5xx` 和连不上直接排除。

实测（从我这台机器的出口看）：

| 源 | 状态码 | 判定 |
|---|---|---|
| docker.1ms.run | 401 | ✅ |
| hub.rat.dev | 302 | ✅ |
| fresno.xyz | 503 | ❌ 排除 |
| docker.adysec.com | 000 | ❌ 排除 |
| dockerhub.anzu.vip | 000 | ❌ 排除 |

你那边网络环境不同，实测可能不一样，但判据本身现在是准的。

> 另外说明：你写的 `fresno.xyz` 是对的，脚本里原来那个 `freeno.xyz` 早就死了（连不上）。已换成你说的这个。

### 2 · GitHub 加速站：从"选第一个通的"改成"选吞吐最大的"

你问的这个问题是这次最关键的发现。原来 `setup_gh_base()` 的逻辑是：

> 直连探测通过（`GITHUB_OK=1`）→ 直接 `GH_BASE="$_raw_base"`，**立刻 return，加速站一个都不测**

而"探测通过"的判据只是"能下到 >50KB 的文件"。所以哪怕直连只有 30 KB/s，也会被判成"可用"并锁死使用，加速站再快也用不上。

实测直连 raw.githubusercontent.com 的吞吐：

```
xy_ailg.sh    237 KB/s
xy_utils.sh    96 KB/s
xy_sync.sh     37 KB/s
```

**确实是"能通但不够快"**，三个文件共 317 KB，慢的时候要等十几秒。

改法：把「直连 + 3 个加速站」四路**并行**测吞吐（各取 64 KB 实测 `speed_download`），按速度降序取第一，谁快用谁。

- 直连最快 → 用直连，并顺带把 `GITHUB_OK=1` 修正过来
- 加速站最快 → 用加速站
- 其余可用源自动排进备选，下载失败时逐个换

四路并行只需最慢那一路的时间，不会叠加等待。

顺带修了两个实测才发现的问题：

- `tvv.tw` 回 **301**，原来不带 `-L` 直接判失败，白白丢掉一个可用的站
- `ghfast.top` 实测只有 **25~39 KB/s**，比直连还慢——所以"加速站一定更快"也是错觉，必须实测比

删掉了已经没人调用的 `probe_accel()`（避免以后误以为它还在生效）。

### 3 · `share_resources.sh`：7.7 KB 却要等 30 秒

这个文件只有 7,733 字节，从 `ailg.ggbond.org` 拉，实测 `speed=3813 B/s`、耗时 2 秒——**慢的全是 TCP 握手和首字节延迟，不是带宽**。而原代码给了 `--max-time 30`，卡住就能占满 30 秒。

改法：

1. 文件本身收进仓库（`scripts/share_resources.sh`），加进 `SCRIPT_FILES`，**跟着其他脚本一起走加速站下载**
2. `xy_ailg.sh` 取用时按三处依次找：`GBOX_TMP` 里的副本 → 脚本同目录副本 → `/etc/g-box/` 下的副本
3. 都没找到才联网拉，超时从 30 秒降到 **8 秒**，并且先试加速站前缀、再回退 `AILG_BASE` 原源
4. 全失败时只 `WARN` 跳过，不影响安装

正常路径下这一步现在**零网络请求**。

> 提醒一句：这份是从上游原样取回的，菜单里仍然有 pikpak / 夸克两项。gbox-lite 已经裁掉了这两个模块，所以选它们不会有实际效果。要不要把菜单也裁成只剩 115，你说一声我再改。

### 4 · 登录信息连打 3 遍

原来只有一行 `INFO "G-Box初始登陆用户名：admin 密码：admin"`，装完往上滚一屏就找不到了。改成用框线连打 3 遍：

```
┌─────────── G-Box 登录信息（第 1/3 遍）───────────┐
│  面板地址：http://192.168.x.x:4567
│  用户名　：admin
│  密　码　：admin
└──────────────────────────────────────────────┘
```

### 5 · 顺手统一：镜像源从三份漂移列表收成一个来源

改的过程中发现同一份 Docker 镜像源在代码里存在**三份**互不一致的清单：

| 位置 | 数量 | 内容 |
|---|---|---|
| `install.sh` `DOCKER_MIRRORS` | 10 个 | 含 `docker.gbox.us.kg`、`freeno.xyz` 等死源 |
| `xy_ailg.sh` `choose_mirrors` | 11 个（另加 `docker.io`） | 又是另一套 |
| `xy_ailg.sh` `REGISTRY_URLS` | 7 个 | 写进 `daemon.json` 的那份，还混着 `docker.fxxk.dedyn.io` |

最危险的是第三份：它是给"修复 Docker 镜像加速"用的，会把列表写进 `/etc/docker/daemon.json`。里面几个源早就死了，一旦写入，之后**所有 `docker pull` 都会超时**——而且这个配置是持久的，脚本重跑也救不回来。

现在收敛成两处（`install.sh` 不能 source 主脚本，只能各留一份）：

- `xy_ailg.sh` 顶部 `GBOX_DOCKER_MIRRORS` 为唯一来源，`choose_mirrors` 和 `REGISTRY_URLS` 都从它派生
- `install.sh` 的 `DOCKER_MIRRORS` 保持同内容，两边都加了「改这里记得同步那边」的注释

旧源已全部清除，`grep` 确认无残留。

### 验证

- 五个脚本 `bash -n` 全过
- 四路并行测速实跑：直连 166 KB/s、ghfast 39 KB/s、tvv.tw 10 KB/s、tbedu 连接失败 → 正确选中直连
- `tvv.tw` 加 `-L` 后从 301 变 206，确认修好
- 新镜像源判据实跑，503/000 两类都被正确排除

---

## v0.1.11

按用户要求做一次**三通道职责审计**，把串线的两处修掉。这一版没有功能性新特性，全是"别让 A 通道的配置污染 B 通道"。

### 通道纪律（写进 `xy_ailg.sh` 文件头 patch 003，后续维护以此为准）

| 通道 | 对象 | 该用谁 | 绝不能用谁 |
|---|---|---|---|
| ① Docker 镜像 | `ailg/g-box`、`ailg/ggbond` | `docker_mirrors.txt` 里的 Docker Hub 镜像站 | GitHub 加速站前缀、`-x` 代理 |
| ② GitHub 文件 | raw 文件、`pg.zip`/`zx.zip`、脚本自身 | GitHub 加速站（ghfast / tbedu / tvv.tw），其次直连 | Docker 镜像站前缀 |
| ③ 容器内 Java | g-box 面板发起的 GitHub 请求 | 局域网代理（`proxy.txt` → `JAVA_TOOL_OPTIONS`） | 环境变量 `HTTP_PROXY`（Java 不认） |

另有两类流量必须**绝对不走代理**：aria2c 拉 111G Emby 镜像（目标是本机 alist）、体积探测与端口检测（目标是本机/局域网）。

### 修掉的两处串线

**1. `ensure_pg_zx` 的候选顺序抢戏了**

v0.1.10 写成了「每个候选先直连、再立即走局域网代理」，结果是裸 GitHub 一失败就把局域网代理拉进宿主机环节——而局域网代理的本职是第③通道，给容器内 Java 用的。

改为严格三段式：

```
① GitHub 加速站（gh_proxy 命中的站 + ghfast + tbedu + tvv）逐个试
② 全失败 → GitHub 直连
③ 再全失败 → 才借用局域网代理兜底
```

**2. aria2c 没有显式声明"不走代理"**

`docker run` 本来不继承宿主环境变量，容器内 aria2 其实拿不到 `http_proxy`；但只要哪天这个假设被打破（比如有人改用 `--env-file`），111G 的镜像下载就会被丢给代理，直接废掉。5 处 `aria2c` 全部补上 `--no-proxy="*"`，把这个"不该走代理"从"碰巧成立"变成"写死在命令里"。

`-x6` 维持不动（P4 与 Ailg 原版一致）。

### 顺带优化

`ensure_pg_zx` 往 `/data` 再放一份时改用 `ln -f`，同一分区用硬链接，省掉第二份 100 MB。用户 `/vol1` 曾经只剩 7 G，这个不能忽略。

---

## v0.1.10

按用户逐条批示修 P0 / P2 / P3 / P5 四项，P4（aria2 `-x6`）维持与 Ailg 原版一致不动。

### P0 · pg / zx 解压失败（`unzip ... exit code 9`）

**病根**：g-box 里的 Java 面板下载 `pg.zip` / `zx.zip` 时自带 4 个加速站（`ghproxy.cc`、`gh-proxy.llyke.com`、`gh-proxy.com`、`cors.zme.ink`），国内全挂，最后裸连 `releases` 磨了 1 小时 37 分仍是半截垃圾——落地 `/data/pg.zip` = 41,943,040 B（正好 40 MiB 整），`unzip -t` 报 `may be a plain executable, not an archive`，于是 `Failed to extract /www/data/pg.zip with exit code 9`。

**治法（双保险，都在宿主机侧，不改镜像）**：

1. **预取**：新增 `ensure_pg_zx()`，容器启动前由宿主机把两个 zip 下好并用 `unzip -t` 验过，直接放到 `/www/data` 与 `/data` 两处，容器起来只需解压。失败只降级不中断安装。
2. **注入 JVM 代理**：新增 `_build_java_proxy_opts()`，把 `proxy.txt` 里的局域网代理翻译成 `-Dhttp.proxyHost/-Dhttp.proxyPort/-Dhttps.proxyHost/-Dhttps.proxyPort/-Dhttp.nonProxyHosts`，以 `JAVA_TOOL_OPTIONS` 注入 g-box。Java 不读 `HTTP_PROXY` 环境变量，只认这套系统属性。

> 用户问的"容器环境变量怎么写局域网代理"，答案就是第二条：`JAVA_TOOL_OPTIONS`，而不是 `HTTP_PROXY`。

**踩到两个必须动态处理的坑**：`releases/latest` 的 tag 拿得到，但 asset 名两个仓库规律不一致——

- pg：仓库 `power721/pg`，文件 `pg.20261213-1025.zip`（有点）
- zx：仓库 `power721/ZX`（大写），文件 `zx20261214-2202.zip`（**没有点**）

硬拼文件名必 404，故改为从 `releases/expanded_assets/<tag>` 页面抓真实路径。tag 本身走「302 目标 + `releases.atom`」双路，避开 GitHub API 未认证 60 次/小时的限流。

### P2 · 删除自建加速站，修全失败时的污染

- 删掉 `xy_utils.sh` 里的 `user_proxy="https://gh.gbox.us.kg/"` 及其入列语句。
- `install.sh` 加速站全探测失败时，`GH_PROXY_VALUE` 由「强行指向 `GH_ACCELS[0]`」改为**留空**，并改为条件 `export`。原来那个失败站会被套到主脚本所有 GitHub 请求上，把本来直连能通的也一起拖死。

### 连带修掉：直连模式下 `gh_curl` 会拼死链

`gh_proxy` 用 `https://` 表示"直连"，但 `gh_curl` 直接做 `"${proxy}${url}"` 字符串拼接，结果是 `https://https://github.com/…`。同一个坑在 `check_proxy_health`（从 `gh_proxy.txt` 读回 `https://` 时）也踩。两处都加了「`https://` 视为空前缀」的处理。

这是 P2 的必经配套：P2 的目标就是让"全失败→退回直连"这条路真的能走通。

### P3 · 代理校验改测真正需要翻的域名

`check_lan_proxy()` 原来测 `https://data.xiaoya.pro/version.txt`——这是国内域名，带分流规则的代理（v2raya / Clash）永远直连通过，校验必然假阳性。改测 `https://raw.githubusercontent.com/xiaoyaliu00/data/main/version.txt`，正则不变。

### P5 · 镜像更新增加版本对比

`update_ailg()` 原来的判定有个危险分支：`[ -z "$local_sha" ] && [ -z "$remote_sha" ]` 在两值皆空时**反而进入"更新"分支**，会 `docker rmi` 掉本地可用镜像再 `pull`；拉不到就只剩回滚。改成三路明确判定：

| 情况 | 行为 |
|---|---|
| 拉不到远端 tag | 明确报「镜像更新失败（本地镜像保持不变）」，`return 1`，**不删本地镜像** |
| 本地 sha == 远端 sha 且镜像存在 | 报「本地已是最新版本（`<sha12>`），无需更新」，`return 0` |
| 远端有新 tag | 打印 `旧 → 新` 后照常拉取，失败回滚旧镜像 |

### P1 · 顺带修正代理说明文案

`ask_proxy_config` 与注释块原来承诺"容器内 `/entrypoint.sh` 会读 `/data/proxy.txt` 导出 `HTTP_PROXY`"。实测：容器是 Alpine + BusyBox，busybox wget **只认小写 `http_proxy`**，大写完全无效；即便给小写，对 https 目标也会被代理回 `503`。文案改为事实描述，并说明 `proxy.txt` 现在还有第二个消费方（`JAVA_TOOL_OPTIONS`）。

### 验证记录

- `bash -n` 三个文件全过。
- tag 获取连测 3 轮稳定：`pg=20261213-1025`、`zx=20261214-2202`。
- asset 路径抓取正确；两个 URL 实测 `-r 0-1048575` 均返回 `206` + 真 zip 魔数。
- `ensure_pg_zx` 单测：`config_dir` 未设时安全跳过；1 MB 损坏 zip 被识别并删除；取不到 tag 时降级不中断。
- `_build_java_proxy_opts` 对 `http://192.168.0.111:20171` 输出正确的 5 个 `-D` 参数；无 `proxy.txt` 时输出空。

---

## v0.1.9

### 真凶：shell 里的代理变量把本机请求也代理了

v0.1.8 上线后现象照旧，但报错前的输出变了：不再打印 `remotesize is: 0`，而是探测静默失败。逐项实测后定位到根因不在超时，而在**代理**：

用户在同一个 SSH 会话里执行过 `export http_proxy=http://127.0.0.1:20171`（拉 GitHub 用），脚本里的 `curl` 会继承这两个变量，于是连 `192.168.0.111:5678`（本机 alist）也被丢给 v2raya：

```
$ curl -x http://127.0.0.1:20171 ... http://192.168.0.111:5678/d/ailg_jf/115/emby/emby-ailg-lite-115-4.9.mp4
HTTP/1.1 503 Service Unavailable
Content-Length: 0            ← 探测解析出 0，判定"远端文件不存在"
```

去掉代理后同一条 URL 完全正常：

```
HTTP/1.1 302 Found
Content-Length: 278
HTTP/1.1 200 OK
Content-Length: 119160923776     媒体库镜像 111G
Content-Length: 9128601216       config 镜像   8.5G
```

上游 Ailg 原脚本这一段与 fork 前完全一致（都是 `--max-time 10`、5 次无间隔重试、失败即 `exit 1`），所以在同样的环境下上游也会以同样方式失败——这不是 fork 引入的问题。

改动：

1. **patch 002：脚本启动时自动把本机与局域网地址写入 `no_proxy` / `NO_PROXY`**（`127.0.0.1`、`localhost`、`::1`，加上 `hostname -I` 返回的局域网 IP）。外网仍走代理，本地直连。
2. `probe_remote_size()` 额外加 `--noproxy '*'`，对 alist 的探测永不经过代理。
3. 失败提示里打印当前 `http_proxy` / `https_proxy`，并给出 `unset http_proxy https_proxy` 的处置办法，避免下次再对着"网络故障"排查半天。

> 注：`no_proxy` 只能按主机名/域名匹配，curl 不支持 CIDR 网段，因此这里枚举的是本机实际网卡地址。若 alist 跑在另一台机器上，请把它的 IP 补进 `no_proxy`。

---

## v0.1.8

### 修复镜像体积探测超时导致的「获取文件大小失败」误判

真机现象：重装 Emby 时脚本在图片还没开始下载就退出：

```
[INFO] 磁盘可用空间：220G
[INFO] 6908 端口通过检测！
remotesize is:  0
remote_config_size is: 0
[ERROR] 获取文件大小失败，请检查网络后重新运行脚本！
```

原因不是网络断、也不是 115 cookie 失效，而是上游这行探测的超时太短：

```bash
remote_size=$(curl -sL -D - -o /dev/null --max-time 10 "$docker_addr/d/ailg_jf/115/emby/xxx.mp4" | grep Content-Length | ...)
```

`--max-time 10`，而 115 分享**首次取直链实测 8~14 秒**（同一账号同一时段实测：锦绣纪 13.85s、百年孤独 8.04s、梦响年代 14.37s、神佑之地 21.4s，命中直链缓存后 1~2ms）。一旦踩线超时，`Content-Length` 就是空值，后面的 `-lt 100000` 判断把它当成「文件不存在」直接 `exit 1`。5 次重试之间没有间隔，每次都在 10 秒被掐断，等于连踩 5 次同一个坑。

同样这两个 URL 手动放宽超时后完全正常：

```
HTTP/1.1 302 Found → https://cdnfhnfile.115cdn.net/...
HTTP/1.1 200 OK
Content-Length: 119160923776        （111G，文件在，可下载）
```

改动：

1. **新增 `probe_remote_size()`**：`--connect-timeout 10 --max-time 60`，最多 3 次、每次间隔 3 秒，并对返回值做纯数字校验，拿到的值小于 100000 字节视为无效继续重试。
2. **本地镜像兜底**：远端探测彻底失败、但本地 `<img>` 已存在且大于 100000 字节时，不再 `exit`，改为 `WARN` 后按本地体积继续。原版逻辑会让「扩容」在断网/风控一秒钟的情况下彻底卡死，且此时容器已被 `docker rm`，等于白白拆掉环境。
3. **提示语**：成功时打印两端的具体字节数，便于对照。

上游这套探测只影响安装/扩容前的预检，不改动镜像本身与下载逻辑。

---

## v0.1.7

### 安装时询问局域网代理，解决小雅启动文件下载卡死
真机现象：G-Box 每次启动会核对 /index 下的四个文件（`index.zip` 17MB、`update.zip`、`tvbox.zip`、`strm.zip`），发现新版本就去 `https://data.xiaoya.pro/` 下载。国内直连实测只有 1.9~4.2 KB/s，17MB 需要约 2.5 小时，而容器下载超时只有 10 分钟，于是每次都下到 800 多 KB 被掐断、校验失败、回滚旧索引，日志里留下两段十几分钟的空转。

实测确认上游镜像早已内置代理开关：`/entrypoint.sh` 开头会检查 `/data/proxy.txt`，存在时 `export HTTP_PROXY` / `HTTPS_PROXY`，并自动把 `*.aliyundrive.com` 加进 `no_proxy`。而下载这四个文件的 `/index.sh` 用的是 `wget`，属于 shell 层，环境变量直接生效。容器内实测：直连 40 秒下 20KB，带上 `HTTP_PROXY` 后同样 40 秒下 143KB，约 7 倍。

1. **安装时询问**。创建 g-box 容器前新增 `ask_proxy_config`，说明这 4 个文件的用途和「仅影响下载、不影响 115 与阿里云盘」，用户填了地址就写进 `<配置目录>/proxy.txt`。
2. **重装不打扰**。检测到 `proxy.txt` 已存在时只问一句「是否修改」，答 N 直接跳过，不动现有配置。
3. **输入容错**。允许省略 `http://`（自动补全），末尾斜杠自动去掉，格式不对原地重问，直接回车视为跳过。
4. **保存前先验证**。用 `check_lan_proxy` 走该代理拉一次 `data.xiaoya.pro/version.txt`，不通时提示「也可能只是源本身慢」，由用户决定是否仍然保存。
5. **非交互保护**。`[ ! -t 0 ]` 时直接返回，避免管道方式安装时卡在询问上。
6. **地址输入不用 readline**。`read -e -p` 的提示串在窄终端（手机 SSH）会被 readline 重绘打乱，代理地址会插进提示文字中间，改成先 `echo` 提示再 `read -r`。

真机验证（飞牛 fnOS，v2raya 20171）：容器启动日志出现 `YoutubeService: use http proxy: 192.168.0.111 20171`，说明 proxy.txt 已被读取；随后 `IndexService: xiaoya index file local: 0.59.89 remote: 0.59.91` → `download` → `updated`，**0.88 秒完成**。此前同样的更新要空转 11~16 分钟后失败回滚。

## v0.1.6

### 加速站探测：从「一票否决」改成「排序 + 兜底」
真机现象：用加速命令启动安装器，`install.sh` 本身是从 `ghfast.top` 下来的，进去之后第三步却报「所有 GitHub 加速站均不可用，将回退直连」，然后 `xy_utils.sh` 直连下载失败。加速站明明能用，却被判死，而且判死之后下载顺序把直连排到了最前面。

1. **超时放宽**。加速站首次访问要回源去 GitHub 现拉，国内链路 + 上游抖动经常 15 秒拉不完 152KB，旧值 `--max-time 15` 正好卡在边界，两次重试全超时就被判成不可用。改为 connect 8s / max 20s。
2. **并行探测**。三个站串行、每站 2 次，最坏要等 90 秒；改成三个站同时测，最坏 40 秒，用 `time_total` 排序取最快的一个。
3. **探测失败不再等于放弃**。旧逻辑探测全败会把源改成直连——在国内这基本等于必败。现在改为「按探测结果排序」，探测全败时仍把 `ghfast.top` 排在第一位进入下载队列，让下载阶段自己去试（下载环节本来就有换源重试）。文案也从「所有加速站均不可用」改成「探测全部未通过，但仍会逐个尝试」。
4. **加速站结果落盘复用**。探测成功的站写进 `<配置目录>/gh_accel.txt`，下次先拿它做一次单站验证，通过就直接用，省掉整轮探测。和已有的 `docker_mirrors.txt` 复用逻辑一个路子。探测失败或站点失效时才回退到全量并行探测。

## v0.1.5

### 配置目录保护
1. **容器被删后再装，配置目录识别不到**。原来的 `get_config_path()` 是从运行中的容器反查 `/data` 挂载源，容器一删就扫不到，直接落到默认 `/etc/xiaoya`——那是个几乎空白的目录，等于从零建站，原来的 `atv.mv.db`（4567 页所有设置）、`docker_address.txt`、媒体库挂载全部白装。新增 `detect_legacy_config_dir()`：在常见位置（`/etc/xiaoya`、`/etc/g-box`、`/vol*/[0-9]*/xiaoya/g-box`、`/volume*/xiaoya`、`/mnt/*/xiaoya/g-box` 等有限 glob，不递归全盘）里找带 `atv.mv.db` / `docker_address.txt` / `myopentoken.txt` / `mytoken.txt` 的目录，找到就列出来并把第一个作为推荐值，回车即用。适配两处：`get_config_path()` 扫不到容器时、G-Box 安装时的默认路径询问。

### Emby 镜像扩容改为「可按总量设置」
2. **扩容是累加式的，越扩越糊涂**。上游 `exp_ailg` 是 `+N` 语义：扩 30 是 30，再扩 30 就是 60，用户没法把「我要总共 100G」直接表达出来，也看不到当前已经扩了多少。现在每次扩容前先显示镜像文件当前大小与脚本记录的累计扩容量，然后让用户选：
   - **1 追加扩容**：和原来一样，在当前基础上再加 N G；
   - **2 设为总量**：直接输入「我总共要扩到多少 G」，脚本换算成 `目标 − 已扩容` 的追加量再交给 `exp_ailg`（目标小于已扩容时直接拦下，不会白跑一次）。
   
   累计值记在镜像同目录的 `<镜像名>.gboxsize`，扩容成功才写入，失败不污染记录。`exp_ailg` 的实际 resize 行为没动——脚本只控制传进去的数值，不动镜像内部结构，风险为零。
3. **速装流程的四个输入同步改造**。原来固定问「下载后需要扩容多少 G」，现在媒体库和 config 两处都走同一套核算逻辑，首次安装没有记录时按「本次数值即扩容总量」处理，与旧行为等价。
4. **顺手修掉一个顺序问题**。速装扩容选择里原来先问扩容大小、再判断序号是否有效，输错序号也得先填一遍数字；改为先确定镜像路径再问扩容大小。

## v0.1.4 补丁 4

10. **NAS 上仍有文件取不到总量**。国内链路到加速站建立连接本身就要 6-10 秒，原先 `--connect-timeout 6` 正好卡在边界上，请求被判超时后没有第二次机会。改为「Range GET 重试 2 次（8s/18s）+ HEAD 兜底」，只有真的拿不到才显示 `--`（此时仍会持续显示已下载量，能看出在动）。

## v0.1.4 补丁 3

9. **部分文件仍显示「总大小 --」**。`Content-Range: bytes 0-0/149399` 的总量在第三个字段，旧写法按空白取第二段拿到的是 `bytes`，解析失败后只能回落 HEAD（加速站对 HEAD 限流）。改为按 `/` 切分取最后一个字段，并优先走 Range GET；三个文件实测均能取到准确总量。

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