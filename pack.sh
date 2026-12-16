#!/bin/bash
# 打发布包：生成 dist/gbox-lite-<version>.tar.gz
# 用法：bash pack.sh [版本号]   不传则读 CHANGELOG 里的最新版本

set -e
cd "$(dirname "$0")"

VERSION="${1:-$(grep -m1 '^## v' CHANGELOG.md | sed 's/^## v//; s/[[:space:]].*//')}"
[ -z "$VERSION" ] && VERSION="0.0.0"

echo "[1/3] 语法检查"
for f in install.sh scripts/*.sh; do
    bash -n "$f" || { echo "  语法错误: $f"; exit 1; }
    echo "  OK $f"
done

echo "[2/3] 编码检查"
for f in install.sh scripts/*.sh; do
    # BOM
    if [ "$(head -c3 "$f" | od -An -tx1 | tr -d ' ')" = "efbbbf" ]; then
        echo "  含 BOM: $f"; exit 1
    fi
    # CRLF
    if grep -q $'\r' "$f"; then
        echo "  含 CRLF: $f"; exit 1
    fi
done
echo "  全部无 BOM、无 CRLF"

echo "[3/3] 打包"
mkdir -p dist
OUT="dist/gbox-lite-${VERSION}.tar.gz"
tar czf "$OUT" \
    --exclude='dist' \
    --exclude='*.log' \
    --exclude='.bak' \
    --exclude='.git' \
    --exclude='.gitignore' \
    -C .. "$(basename "$PWD")"
echo "  已生成 $OUT（$(du -h "$OUT" | cut -f1)）"
echo
echo "校验："
tar tzf "$OUT" | head -20
echo
echo "发布步骤："
echo "  1. 确认 install.sh 顶部的 GH_OWNER / GH_REPO / GH_BRANCH 指向你的 GitHub 账号（当前 tgszy/gbox-lite）"
echo "  2. git add . && git commit -m 'release v${VERSION}' && git push"
echo "  3. 在 GitHub Release 里上传 $OUT"