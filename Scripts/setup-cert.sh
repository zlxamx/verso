#!/bin/bash
# 生成并信任本地代码签名证书「Verso Local Dev」（方案 §2 签名）。
# 身份固定后，每次重编签名不变，钥匙串里的 API Key 不会反复弹授权框。已存在则跳过。
# 需要用户本人运行：最后一步「信任证书」会弹系统密码框。
set -euo pipefail
NAME="Verso Local Dev"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

allow_codesign() {
  # 只加 -T /usr/bin/codesign 不够：新版 macOS 还要把 Apple 工具写进私钥的 partition list，
  # 否则每次 codesign 都会弹「codesign 想使用钥匙串中的密钥」并卡住命令行。这一步会在终端里要登录钥匙串密码。
  echo "→ 允许 codesign 不弹框使用私钥（请输入登录钥匙串密码，也就是开机密码）"
  security set-key-partition-list -S apple-tool:,apple: -s -l "${NAME}" "${KEYCHAIN}" >/dev/null
}

if security find-identity -v -p codesigning | grep -q "\"${NAME}\""; then
  echo "✓ 证书「${NAME}」已存在。"
  allow_codesign
  echo "✓ 完成。"
  exit 0
fi

TMP=$(mktemp -d)
trap 'rm -rf "${TMP}"' EXIT
cat > "${TMP}/cert.cnf" <<CNF
[ req ]
distinguished_name = dn
x509_extensions = ext
prompt = no
[ dn ]
CN = ${NAME}
[ ext ]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CNF

echo "→ 生成 2048 位密钥和 10 年有效期的自签名证书"
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "${TMP}/cert.cnf" \
  -keyout "${TMP}/key.pem" -out "${TMP}/cert.pem" 2>/dev/null
PASS="verso-$RANDOM-$RANDOM"
/usr/bin/openssl pkcs12 -export -inkey "${TMP}/key.pem" -in "${TMP}/cert.pem" -name "${NAME}" \
  -out "${TMP}/cert.p12" -passout "pass:${PASS}" 2>/dev/null

if ! security find-certificate -c "${NAME}" "${KEYCHAIN}" >/dev/null 2>&1; then
  echo "→ 导入登录钥匙串（只允许 codesign 使用私钥）"
  security import "${TMP}/cert.p12" -k "${KEYCHAIN}" -P "${PASS}" -T /usr/bin/codesign >/dev/null
fi

echo "→ 设为代码签名可信（会弹系统密码框）"
security find-certificate -c "${NAME}" -p "${KEYCHAIN}" > "${TMP}/installed.pem"
security add-trusted-cert -r trustRoot -p codeSign -k "${KEYCHAIN}" "${TMP}/installed.pem"
allow_codesign

if security find-identity -v -p codesigning | grep -q "\"${NAME}\""; then
  echo "✓ 完成：$(security find-identity -v -p codesigning | grep "\"${NAME}\"")"
else
  echo "✗ 证书已导入，但没有出现在可用的代码签名身份里，请把上面的输出发给我。" >&2
  exit 1
fi
