#!/usr/bin/env bash
# 관리자 페이지(/admin) 비밀번호를 설정합니다. 비밀번호는 화면에 표시되지 않고,
# PBKDF2 해시만 AWS SSM Parameter Store(SecureString)에 저장됩니다.
# 사용: ./set-admin-password.sh   (terraform apply 이후)
set -euo pipefail
PROFILE="${AWS_PROFILE:-unitop}"
NAME="/unitop/admin-password"

read -rsp "새 관리자 비밀번호 (12자 이상): " PW; echo
read -rsp "한 번 더 입력: " PW2; echo
[ "$PW" = "$PW2" ] || { echo "두 비밀번호가 다릅니다." >&2; exit 1; }
[ "${#PW}" -ge 12 ] || { echo "12자 이상이어야 합니다." >&2; exit 1; }

TMP=$(mktemp); chmod 600 "$TMP"; trap 'rm -f "$TMP"' EXIT
PW="$PW" NAME="$NAME" python3 -I - > "$TMP" <<'PY'
import hashlib, json, os
pw, salt, iters = os.environ["PW"], os.urandom(16), 260000
digest = hashlib.pbkdf2_hmac("sha256", pw.encode(), salt, iters).hex()
print(json.dumps({"Name": os.environ["NAME"], "Type": "SecureString", "Overwrite": True,
                  "Value": f"pbkdf2${iters}${salt.hex()}${digest}"}))
PY
aws ssm put-parameter --profile "$PROFILE" --cli-input-json "file://$TMP" >/dev/null
echo "관리자 비밀번호가 설정되었습니다. (이전 로그인은 모두 만료됩니다)"
