#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""gbox_panel.py —— g-box 面板（4567）批量配置工具

绕过网页，直接调面板自己的 HTTP API 把 115 账号、功能开关、外网地址一次写好。
不开数据库文件、不停容器、不需要点网页。

调用链（全部来自面板前端 index-*.js 的真实调用，非猜测）：
    登录      POST /api/accounts/login              -> {token}
    鉴权      header  X-ACCESS-TOKEN: <token>
    读配置    GET  /api/settings                    -> {name: value, ...}
    写配置    POST /api/settings  {name, value}
    账号列表  GET  /api/pan/accounts
    账号保存  POST /api/pan/accounts              （新建）
              POST /api/pan/accounts/<id>          （更新）
    外网地址  POST /api/update-url    {url, file}
              POST /api/run-script    {scriptPath: /usr/bin/update_url.sh}
    重启      POST /api/settings/restart-gbox

用法：
    gbox_panel.py status
    gbox_panel.py get [KEY ...]
    gbox_panel.py set KEY=VALUE [KEY=VALUE ...]
    gbox_panel.py account
    printf '%s' "$COOKIE" | gbox_panel.py account-save --master yes
    gbox_panel.py url --emby https://emby.xxx --alist https://alist.xxx
    gbox_panel.py restart
"""

import json
import os
import re
import sys
import time
import urllib.error
import urllib.request

BASE = os.environ.get("GBOX_API", "http://127.0.0.1:4567").rstrip("/")
USER = os.environ.get("GBOX_PANEL_USER", "admin")
PASS = os.environ.get("GBOX_PANEL_PASS", "admin")
def _env_int(name, default):
    """读整型环境变量。写成 '20s'、'abc' 这类值时用默认值兜住，而不是抛 ValueError 崩栈。"""
    raw = os.environ.get(name)
    if raw is None or not str(raw).strip():
        return default
    try:
        v = int(str(raw).strip())
    except (TypeError, ValueError):
        print(f"  ! 环境变量 {name}={raw!r} 不是整数，已按默认值 {default} 处理", file=sys.stderr)
        return default
    return v if v > 0 else default


TIMEOUT = _env_int("GBOX_API_TIMEOUT", 20)

TOKEN = ""


# ─────────────────────────── HTTP ───────────────────────────
def call(method, path, body=None, token=None, timeout=None):
    """返回 (status_code, data)。网络层失败返回 (0, 错误字符串)。"""
    url = BASE + path
    payload = json.dumps(body, ensure_ascii=False).encode("utf-8") if body is not None else None
    req = urllib.request.Request(url, data=payload, method=method)
    if payload is not None:
        req.add_header("Content-Type", "application/json")
    tk = token if token is not None else TOKEN
    if tk:
        req.add_header("X-ACCESS-TOKEN", tk)
    try:
        with urllib.request.urlopen(req, timeout=timeout or TIMEOUT) as r:
            raw = r.read().decode("utf-8", "replace")
            try:
                return r.status, json.loads(raw) if raw.strip() else None
            except ValueError:
                return r.status, raw
    except urllib.error.HTTPError as e:
        detail = e.read().decode("utf-8", "replace")[:200]
        return e.code, detail
    except Exception as e:  # 连接被拒、超时、DNS
        return 0, str(e)


def login(quiet=False):
    """登录拿 token。成功返回 True。"""
    global TOKEN
    code, data = call("POST", "/api/accounts/login", {"username": USER, "password": PASS}, token="")
    if code == 200 and isinstance(data, dict) and data.get("token"):
        TOKEN = data["token"]
        if not quiet:
            print("  登录成功")
        return True
    if not quiet:
        print(f"  登录失败：HTTP {code} {data}")
        print(f"  当前用的凭证是 {USER}/{'*' * len(PASS)}，可用环境变量 GBOX_PANEL_USER / GBOX_PANEL_PASS 覆盖")
    return False


def need_login():
    if TOKEN or login(quiet=True):
        return True
    print("✗ 无法登录面板")
    return False


def ok(status, data):
    return 200 <= status < 300


# ─────────────────────────── 子命令 ───────────────────────────
def cmd_status():
    print(f"面板地址：{BASE}")
    code, _ = call("GET", "/api/settings", token="")
    if code == 403:
        print("  端口已开（无 token 返回 403，说明面板在正常响应）")
    elif code == 0:
        print(f"  ✗ 连不上：端口没开或面板还没起来")
        return 1
    else:
        print(f"  意外响应：HTTP {code}")
    if not login():
        return 1
    code, d = call("GET", "/api/settings")
    if ok(code, d) and isinstance(d, dict):
        print(f"  可读配置 {len(d)} 项，面板 app_version={d.get('app_version', '?')}")
        return 0
    print(f"  ✗ 读配置失败：HTTP {code}")
    return 1


def cmd_get(keys):
    if not need_login():
        return 1
    code, d = call("GET", "/api/settings")
    if not ok(code, d) or not isinstance(d, dict):
        print(f"✗ 读取失败：HTTP {code} {d}")
        return 1
    for k in (keys or sorted(d)):
        print(f"  {k:<34} = {d.get(k, '<未设置>')}")
    return 0


def cmd_set(pairs):
    """pairs 形如 ['delete115Folder=true', 'delete_delay_time=5']"""
    if not pairs:
        print("用法: set KEY=VALUE [KEY=VALUE ...]")
        return 1
    if not need_login():
        return 1
    fails = 0
    for item in pairs:
        if "=" not in item:
            print(f"  ✗ 格式错误：{item}")
            fails += 1
            continue
        k, v = item.split("=", 1)
        k = k.strip()
        code, resp = call("POST", "/api/settings", {"name": k, "value": v})
        if ok(code, resp):
            print(f"  ✓ {k} = {v}")
        else:
            print(f"  ✗ {k} 写入失败：HTTP {code} {resp}")
            fails += 1
    return 0 if fails == 0 else 1


def _mask(cookie):
    if not cookie:
        return "<空>"
    if len(cookie) <= 30:
        return cookie[:10] + "***"
    return f"{cookie[:22]}***{cookie[-10:]}({len(cookie)}字符)"


def cmd_account():
    if not need_login():
        return 1
    code, d = call("GET", "/api/pan/accounts")
    if not ok(code, d):
        print(f"✗ 读取账号失败：HTTP {code} {d}")
        return 1
    if not isinstance(d, list) or not d:
        print("  当前没有配置任何网盘账号")
        return 0
    for a in d:
        print(f"  [id={a.get('id')}] {a.get('name')}  type={a.get('type')}"
              f"  主账号={a.get('master')}  走代理={a.get('useProxy')}")
        print(f"      folder={a.get('folder') or '(空)'}  cookie={_mask(a.get('cookie'))}")
    return 0


def find_115_account():
    """返回现有的 115 账号 dict，没有则 None"""
    code, cur = call("GET", "/api/pan/accounts")
    if not ok(code, cur):
        return None, f"HTTP {code} {str(cur)[:200]}"
    for a in (cur if isinstance(cur, list) else []):
        if a.get("type") == "PAN115" or a.get("cloudType") == "115":
            return a, None
    return None, None


def cmd_account_save(opts):
    """新建或更新 115 账号。cookie 从 stdin 读（避免出现在 ps 里）。"""
    if not need_login():
        return 1
    cookie = sys.stdin.read().strip() if "--cookie-stdin" in opts else ""
    if not cookie:
        cookie = os.environ.get("GBOX_115_COOKIE", "").strip()
    target, err = find_115_account()
    if err:
        print(f"✗ 读取账号失败：{err}")
        return 1
    if target is None and not cookie:
        print("✗ 还没有 115 账号，且没给 cookie，无法新建")
        return 1

    def opt(flag, default=None):
        if flag in opts:
            i = opts.index(flag)
            if i + 1 < len(opts):
                return opts[i + 1]
        return default

    body = dict(target) if target else {}
    body.setdefault("type", "PAN115")
    body["name"] = opt("--name") or body.get("name") or "115"
    body["folder"] = opt("--folder", body.get("folder") or "0")
    body["master"] = (opt("--master", "yes").lower() not in ("no", "false", "0", "否", "n"))
    body["useProxy"] = (opt("--use-proxy", "no").lower() in ("yes", "true", "1", "是", "y"))
    if cookie:
        body["cookie"] = cookie
    if not body.get("cookie"):
        print("✗ 账号没有 cookie，无法保存")
        return 1

    if target and target.get("id"):
        path = f"/api/pan/accounts/{target['id']}"
        action = f"更新已有账号 id={target['id']}"
    else:
        path = "/api/pan/accounts"
        action = "新建账号"
    code, resp = call("POST", path, body)
    if ok(code, resp):
        print(f"  ✓ {action}：{body['name']}  主账号={body['master']}  走代理={body['useProxy']}"
              f"  cookie {len(body['cookie'])} 字符")
        return 0
    print(f"  ✗ {action}失败：HTTP {code} {str(resp)[:300]}")
    return 1


def _norm_url(label, url):
    """落盘前规范化外网地址，返回 (url, 错误)。

    协议头必须校验：写成 emby.example.com（漏掉 https://）时，原实现会把它原样写进
    /data/embyurl.txt，Emby 对外宣告的地址整条就是错的，现象和内网/外网播放异常一模一样，
    极难往这上面想。
    """
    u = (url or "").strip()
    if not u:
        return None, "地址为空"
    m = re.match(r"^([a-zA-Z][a-zA-Z0-9+.\-]*)://", u)
    if not m:
        u = "https://" + u
        print(f"  ! {label} 地址缺少协议头，已按 https 处理：{u}")
        m = re.match(r"^([a-zA-Z][a-zA-Z0-9+.\-]*)://", u)
    scheme = m.group(1).lower()
    if scheme not in ("http", "https"):
        return None, f"不支持 {scheme}://，只支持 http 或 https"
    rest = u[m.end():]
    host = rest.split("/")[0]
    hostname = host.split("@")[-1].split(":")[0]
    # 必须是带点的主机名 / IP / localhost，光写 http:// 或 https:/// 一律拒绝
    if not hostname or ("." not in hostname and hostname != "localhost"):
        return None, "缺少有效主机名"
    path = rest[len(host):].rstrip("/")
    return f"{scheme}://{host}{path}", None


def cmd_url(opts):
    """更新外网访问地址。面板的做法是 update-url 写文件 + run-script 刷配置。"""
    if not need_login():
        return 1

    def opt(flag):
        if flag in opts:
            i = opts.index(flag)
            if i + 1 < len(opts):
                return opts[i + 1]
        return None

    jobs = []
    for flag, label, path in (("--emby", "Emby", "/data/embyurl.txt"),
                              ("--alist", "Alist", "/data/alisturl.txt"),
                              ("--jellyfin", "Jellyfin", "/data/jellyfinurl.txt")):
        raw = opt(flag)
        if raw is None:
            continue
        u, err = _norm_url(label, raw)
        if err:
            print(f"  ✗ {label} 地址不合法（{err}）：{raw}")
            return 1
        jobs.append((label, u, path))

    if not jobs:
        print("用法: url --emby URL [--alist URL] [--jellyfin URL]")
        return 1

    fails = 0
    for label, url, path in jobs:
        code, resp = call("POST", "/api/update-url", {"url": url, "file": path})
        if not ok(code, resp):
            print(f"  ✗ {label} 地址写入失败：HTTP {code} {str(resp)[:200]}")
            fails += 1
            continue
        code2, resp2 = call("POST", "/api/run-script", {"scriptPath": "/usr/bin/update_url.sh"})
        if not ok(code2, resp2):
            print(f"  ! {label} 地址已存（{path}），但刷新脚本返回 HTTP {code2}")
        print(f"  ✓ {label} 外网地址 = {url}")
    return 0 if fails == 0 else 1


def cmd_restart():
    if not need_login():
        return 1
    print("  正在重启 g-box 容器……")
    code, resp = call("POST", "/api/settings/restart-gbox", {})
    if ok(code, resp):
        print("  ✓ 重启指令已下发")
        return 0
    print(f"  ✗ 重启失败：HTTP {code} {str(resp)[:200]}")
    return 1


def cmd_preset():
    """打印可配置字段清单（给交互菜单用）"""
    table = [
        ("delete115Folder", "清理115[我的接收]目录", "bool"),
        ("cleanPassword", "115清理安全密码", "str"),
        ("ali_to_115", "开启阿里快传115", "bool"),
        ("auto_update", "开启重启自动更新", "bool"),
        ("delete_delay_time", "网盘文件删除延时", "int"),
        ("emby_memory_auto_clean", "速装Emby内存自动清理", "bool"),
        ("emby_memory_threshold_mb", "内存阀值(MB)", "int"),
        ("emby_memory_check_interval_min", "监控间隔(分钟)", "int"),
        ("replace_ali_token", "订阅替换阿里token地址", "bool"),
        ("enable_https", "订阅域名支持HTTPS", "bool"),
        ("debug_log", "开启调试日志", "bool"),
        ("alist_debug", "开启AList调试模式", "bool"),
        ("mix_site_source", "混合站点来源", "bool"),
        ("tmdb_api_key", "TMDB API Key", "str"),
    ]
    for name, label, kind in table:
        print(f"{name}\t{label}\t{kind}")
    return 0


# ─────────────────────────── 交互向导 ───────────────────────────
def _readline(prompt):
    """统一读一行；Ctrl+D / EOF 返回 None 表示放弃"""
    try:
        return input(prompt)
    except EOFError:
        print()
        return None


def _ask_bool(label, cur_raw, fallback):
    """是/否项。显示当前值作默认，回车保持不变。"""
    # 面板返回的可能是 JSON 布尔 true/false，也可能是字符串 "true"/"false"：
    # 只判 isinstance(str) 时，真布尔值会走 fallback，界面上显示的是猜测值而不是真实值
    if isinstance(cur_raw, bool):
        cur = cur_raw
    elif isinstance(cur_raw, str):
        cur = cur_raw.strip().lower() in ("true", "1", "yes", "是", "开")
    elif isinstance(cur_raw, (int, float)):
        cur = bool(cur_raw)
    else:
        cur = fallback
    ans = _readline(f"  {label:<28}[{'Y/n' if cur else 'y/N'}] ")
    if ans is None:
        raise KeyboardInterrupt
    ans = ans.strip().lower()
    if not ans:
        return cur, False
    v = ans in ("y", "yes", "1", "是", "开", "true")
    return v, (v != cur)


def _ask_text(label, cur, allow_empty=True):
    shown = f"当前 {cur}" if cur else "当前为空"
    ans = _readline(f"  {label:<28}{shown}\n    → ")
    if ans is None:
        raise KeyboardInterrupt
    ans = ans.strip()
    if not ans:
        return cur, False
    return ans, (ans != cur)


def cmd_wizard():
    """交互式一次配完：115 账号 + 高级设置 + 外网地址"""
    print("\n" + "═" * 62)
    print(" 4567 面板一键配置  （走面板官方 API，不停容器、不碰数据库）")
    print("═" * 62)

    if not login():
        return 1
    code, cur = call("GET", "/api/settings")
    if not ok(code, cur) or not isinstance(cur, dict):
        print(f"✗ 读不到当前配置：HTTP {code}")
        return 1
    acct, err = find_115_account()
    if err:
        print(f"✗ 读不到账号列表：{err}")
        return 1

    changes = []   # [(name, value, label)]
    acct_change = {}

    try:
        # ── 115 网盘账号 ──
        print("\n【115 网盘账号】")
        if acct:
            print(f"  已有账号：{acct.get('name')}  cookie {len(acct.get('cookie') or '')} 字符")
            print("  要换 cookie 就粘贴新的（整段），直接回车 = 不修改")
        else:
            print("  还没有 115 账号，请粘贴 cookie（形如 UID=xxx_A1_xxx; CID=...; SEID=...）")
        ck = _readline("    cookie → ")
        if ck is None:
            raise KeyboardInterrupt
        ck = ck.strip()
        if ck:
            acct_change["cookie"] = ck
            print(f"    ✓ 已接收 {len(ck)} 字符")

        cur_master = acct.get("master") if acct else True
        v, ch = _ask_bool("主账号", "true" if cur_master else "false", True)
        if ch or not acct:
            acct_change["master"] = v

        cur_proxy = acct.get("useProxy") if acct else False
        v, ch = _ask_bool("走本地代理", "true" if cur_proxy else "false", False)
        if ch or not acct:
            acct_change["useProxy"] = v

        # ── 高级设置 ──
        print("\n【高级设置】")
        for name, label in [
            ("delete115Folder", "清理115[我的接收]目录"),
            ("ali_to_115", "开启阿里快传115"),
            ("auto_update", "开启重启自动更新"),
        ]:
            v, ch = _ask_bool(label, cur.get(name), name in ("delete115Folder", "ali_to_115"))
            if ch:
                changes.append((name, "true" if v else "false", label))

        v, ch = _ask_text("115清理安全密码", cur.get("cleanPassword") or "")
        if ch:
            changes.append(("cleanPassword", v, "115清理安全密码"))

        while True:
            v, ch = _ask_text("网盘文件删除延时(秒)", cur.get("delete_delay_time") or "0")
            if not ch:
                break
            if v.isdigit():
                changes.append(("delete_delay_time", v, "网盘文件删除延时"))
                break
            print("    ! 请输入整数秒（0 表示不延时）")

        # ── Emby 内存自动清理 ──
        print("\n【Emby 内存自动清理】")
        v, ch = _ask_bool("开启自动清理", cur.get("emby_memory_auto_clean"), True)
        if ch:
            changes.append(("emby_memory_auto_clean", "true" if v else "false", "内存自动清理"))

        for name, label, dflt in [
            ("emby_memory_threshold_mb", "内存阀值(MB)", "2048"),
            ("emby_memory_check_interval_min", "监控间隔(分钟)", "60"),
        ]:
            while True:
                v, ch = _ask_text(label, cur.get(name) or dflt)
                if not ch:
                    break
                if v.isdigit() and int(v) > 0:
                    changes.append((name, v, label))
                    break
                print("    ! 请输入正整数")

        # ── 外网地址 ──
        print("\n【外网访问地址】（留空跳过，格式 https://xxx.yyy）")
        urls = {}
        for flag, label, curval in [
            ("--emby", "Emby 外网地址", cur.get("embyurl")),
            ("--alist", "Alist 外网地址", cur.get("alisturl")),
        ]:
            v, ch = _ask_text(label, curval or "")
            if ch:
                if not v.startswith("http"):
                    print("    ! 地址要以 http:// 或 https:// 开头，已忽略此项")
                else:
                    urls[flag] = v
    except KeyboardInterrupt:
        print("\n已取消，什么都没写入。")
        return 1

    # ── 汇总确认 ──
    if not changes and not acct_change and not urls:
        print("\n没有任何改动。")
        return 0

    print("\n" + "─" * 62)
    print("将要写入：")
    if acct_change:
        bits = []
        if "cookie" in acct_change:
            bits.append(f"cookie({len(acct_change['cookie'])}字符)")
        if "master" in acct_change:
            bits.append(f"主账号={acct_change['master']}")
        if "useProxy" in acct_change:
            bits.append(f"走代理={acct_change['useProxy']}")
        print(f"  115 账号：" + "，".join(bits))
    for name, value, label in changes:
        shown = value if name != "cleanPassword" else ("*" * len(value))
        print(f"  {label:<24} = {shown}")
    for flag, url in urls.items():
        print(f"  {'Emby' if flag == '--emby' else 'Alist'} 外网地址 = {url}")
    print("─" * 62)
    ans = _readline("确认写入？[Y/n] ")
    if ans is None or ans.strip().lower() in ("n", "no", "否"):
        print("已取消，什么都没写入。")
        return 1

    # ── 执行 ──
    print()
    fails = 0
    if changes:
        rc = cmd_set([f"{n}={v}" for n, v, _ in changes])
        fails += 1 if rc else 0
    if acct_change:
        opts = ["--cookie-stdin"]
        if "master" in acct_change:
            opts += ["--master", "yes" if acct_change["master"] else "no"]
        if "useProxy" in acct_change:
            opts += ["--use-proxy", "yes" if acct_change["useProxy"] else "no"]
        saved = sys.stdin
        try:
            import io as _io
            sys.stdin = _io.StringIO(acct_change.get("cookie", ""))
            rc = cmd_account_save(opts)
            fails += 1 if rc else 0
        finally:
            sys.stdin = saved
    if urls:
        rc = cmd_url([x for kv in urls.items() for x in kv])
        fails += 1 if rc else 0

    if fails:
        print(f"\n⚠ 有 {fails} 项失败，请检查上面的报错")
        return 1

    print("\n✓ 全部写入成功")
    ans = _readline("现在重启 g-box 让账号和开关生效？[Y/n] ")
    if ans is not None and ans.strip().lower() not in ("n", "no", "否"):
        return cmd_restart()
    print("  已跳过重启。注意：115 账号和部分开关需要重启 g-box 才生效。")
    return 0


# ─────────────────────────── 入口 ───────────────────────────
def main():
    argv = sys.argv[1:]
    if not argv or argv[0] in ("-h", "--help", "help"):
        print(__doc__)
        return 0
    cmd, args = argv[0], argv[1:]
    if cmd == "status":
        return cmd_status()
    if cmd == "get":
        return cmd_get(args)
    if cmd == "set":
        return cmd_set(args)
    if cmd == "account":
        return cmd_account()
    if cmd == "account-save":
        return cmd_account_save(args)
    if cmd == "url":
        return cmd_url(args)
    if cmd == "restart":
        return cmd_restart()
    if cmd == "preset":
        return cmd_preset()
    if cmd == "wizard":
        return cmd_wizard()
    print(f"未知命令：{cmd}\n", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
# EOF:gbox_panel.py
