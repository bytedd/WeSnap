#!/bin/bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SRC_PNG="${1:-${PROJECT_DIR}/assets/icon.png}"
OUT_ICNS="${2:-${PROJECT_DIR}/Resources/AppIcon.icns}"

if [[ ! -f "${SRC_PNG}" ]]; then
  echo "错误：找不到源图标文件 ${SRC_PNG}" >&2
  exit 1
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "${TMP_DIR}"' EXIT
ICONSET="${TMP_DIR}/AppIcon.iconset"
mkdir -p "${ICONSET}"

sips -s format png -z 16 16     "${SRC_PNG}" --out "${ICONSET}/icon_16x16.png"      >/dev/null
sips -s format png -z 32 32     "${SRC_PNG}" --out "${ICONSET}/icon_16x16@2x.png"   >/dev/null
sips -s format png -z 32 32     "${SRC_PNG}" --out "${ICONSET}/icon_32x32.png"      >/dev/null
sips -s format png -z 64 64     "${SRC_PNG}" --out "${ICONSET}/icon_32x32@2x.png"   >/dev/null
sips -s format png -z 128 128   "${SRC_PNG}" --out "${ICONSET}/icon_128x128.png"    >/dev/null
sips -s format png -z 256 256   "${SRC_PNG}" --out "${ICONSET}/icon_128x128@2x.png" >/dev/null
sips -s format png -z 256 256   "${SRC_PNG}" --out "${ICONSET}/icon_256x256.png"    >/dev/null
sips -s format png -z 512 512   "${SRC_PNG}" --out "${ICONSET}/icon_256x256@2x.png" >/dev/null
sips -s format png -z 512 512   "${SRC_PNG}" --out "${ICONSET}/icon_512x512.png"    >/dev/null
sips -s format png -z 1024 1024 "${SRC_PNG}" --out "${ICONSET}/icon_512x512@2x.png" >/dev/null

mkdir -p "$(dirname "${OUT_ICNS}")"

if iconutil -c icns "${ICONSET}" -o "${OUT_ICNS}" 2>/dev/null; then
  echo "==> 已通过 iconutil 生成图标: ${OUT_ICNS}"
else
  # 兼容沙盒或无 XPC 环境：按 Apple ICNS 规范直接打包 PNG 块
  python3 - "${ICONSET}" "${OUT_ICNS}" << 'PYEOF'
import os, struct, sys

iconset_dir, out_path = sys.argv[1], sys.argv[2]
mapping = [
    (b"icp4", "icon_16x16.png"),
    (b"ic11", "icon_16x16@2x.png"),
    (b"icp5", "icon_32x32.png"),
    (b"ic12", "icon_32x32@2x.png"),
    (b"icp6", "icon_32x32@2x.png"),
    (b"ic07", "icon_128x128.png"),
    (b"ic13", "icon_128x128@2x.png"),
    (b"ic08", "icon_256x256.png"),
    (b"ic14", "icon_256x256@2x.png"),
    (b"ic09", "icon_512x512.png"),
    (b"ic10", "icon_512x512@2x.png"),
]
chunks = []
for ostype, filename in mapping:
    with open(os.path.join(iconset_dir, filename), "rb") as f:
        data = f.read()
    chunks.append(ostype + struct.pack(">I", len(data) + 8) + data)

body = b"".join(chunks)
with open(out_path, "wb") as f:
    f.write(b"icns" + struct.pack(">I", len(body) + 8) + body)
PYEOF
  echo "==> 已生成标准 ICNS 图标: ${OUT_ICNS}"
fi
