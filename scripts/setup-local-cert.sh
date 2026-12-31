#!/bin/bash
set -euo pipefail

CERT_NAME="${1:-WeSnap Dev}"
if [[ -z "${CERT_NAME}" || "${CERT_NAME}" == *$'\n'* || "${CERT_NAME}" == *$'\r'* || "${CERT_NAME}" == *\"* ]]; then
  echo "错误：证书名称包含非法字符。" >&2
  exit 1
fi

KEYCHAIN="${HOME}/Library/Keychains/login.keychain-db"

if security find-identity -v -p codesigning 2>/dev/null | grep -Fq "\"${CERT_NAME}\""; then
  echo "==> 已检测到本地代码签名证书: ${CERT_NAME}，无需重复创建。"
  exit 0
fi

TMP_DIR="$(mktemp -d)"
chmod 700 "${TMP_DIR}"
trap 'rm -rf "${TMP_DIR}"' EXIT

PASS_FILE="${TMP_DIR}/p12.pass"
(umask 077 && openssl rand -hex 16 > "${PASS_FILE}")

cat > "${TMP_DIR}/cert.cfg" << EOF
[req]
distinguished_name = req_dn
x509_extensions = codesign_ext
prompt = no

[req_dn]
CN = ${CERT_NAME}
O = WeSnap Local Development

[codesign_ext]
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
EOF

echo "==> 正在生成 10 年期本地代码签名证书 (${CERT_NAME})..."
openssl req -x509 -newkey rsa:2048 -nodes \
  -keyout "${TMP_DIR}/key.pem" \
  -out "${TMP_DIR}/cert.pem" \
  -days 3650 \
  -config "${TMP_DIR}/cert.cfg" \
  -extensions codesign_ext >/dev/null 2>&1

openssl pkcs12 -export \
  -legacy \
  -out "${TMP_DIR}/cert.p12" \
  -inkey "${TMP_DIR}/key.pem" \
  -in "${TMP_DIR}/cert.pem" \
  -passout "file:${PASS_FILE}" >/dev/null 2>&1 || \
openssl pkcs12 -export \
  -out "${TMP_DIR}/cert.p12" \
  -inkey "${TMP_DIR}/key.pem" \
  -in "${TMP_DIR}/cert.pem" \
  -passout "file:${PASS_FILE}" >/dev/null 2>&1

echo "==> 正在导入证书到登录钥匙串（如弹出系统密码框请授权）..."
P12_PASS="$(cat "${PASS_FILE}")"
security import "${TMP_DIR}/cert.p12" \
  -k "${KEYCHAIN}" \
  -P "${P12_PASS}" \
  -T /usr/bin/codesign \
  -T /usr/bin/security
unset P12_PASS

echo "==> 正在将证书设为登录钥匙串代码签名受信任..."
security add-trusted-cert -r trustRoot -p codeSign -k "${KEYCHAIN}" "${TMP_DIR}/cert.pem"

echo ""
echo "==> 完成！验证当前可用签名身份："
security find-identity -v -p codesigning | grep -F "${CERT_NAME}" || true
echo ""
echo "此后运行 ./build.sh 或 ./scripts/package-dmg.sh 将自动使用「${CERT_NAME}」签名，"
echo "重新编译覆盖安装后 macOS 屏幕录制权限将永久保留。"
