"""관리자 Lambda: 비밀번호 로그인 + 문의 조회/관리 + 알림 수신자 관리.

- 비밀번호는 SSM Parameter Store(SecureString)에 PBKDF2 해시로만 저장된다.
- 로그인에 성공하면 8시간짜리 서명 토큰을 발급하고, 이후 모든 관리자 API는 토큰을 검사한다.
- 비밀번호는 ../set-admin-password.sh 로만 변경한다. 바꾸면 해시가 달라져 기존 토큰이 모두 무효가 된다.
"""
import base64
import hashlib
import hmac
import json
import os
import re
import time
from decimal import Decimal

import boto3

TABLE = boto3.resource("dynamodb").Table(os.environ["TABLE"])
SNS = boto3.client("sns")
SSM = boto3.client("ssm")
TOPIC_ARN = os.environ["TOPIC_ARN"]
PARAM = os.environ["PASSWORD_PARAM"]

STATUSES = {"new", "done"}
EMAIL_RE = re.compile(r"^[^@\s]{1,64}@[^@\s]+\.[^@\s]+$")
TOKEN_TTL = 8 * 3600
MAX_FAILS, LOCK_SECONDS = 8, 300

_cache = {"value": None, "at": 0.0}


def _stored():
    """저장된 비밀번호 해시 (30초 캐시)."""
    if _cache["value"] is None or time.time() - _cache["at"] > 30:
        _cache["value"] = SSM.get_parameter(Name=PARAM, WithDecryption=True)["Parameter"]["Value"]
        _cache["at"] = time.time()
    return _cache["value"]


def _hash(password, salt_hex, iterations):
    return hashlib.pbkdf2_hmac("sha256", password.encode(), bytes.fromhex(salt_hex), int(iterations)).hex()


def _check_password(password):
    stored = _stored()
    if not stored.startswith("pbkdf2$"):
        return False  # 아직 비밀번호가 설정되지 않음
    _, iters, salt, digest = stored.split("$")
    return hmac.compare_digest(_hash(password, salt, iters), digest)


def _b64(b):
    return base64.urlsafe_b64encode(b).decode().rstrip("=")


def _sign(payload_b64):
    return _b64(hmac.new(_stored().encode(), payload_b64.encode(), hashlib.sha256).digest())


def _issue_token():
    payload = _b64(json.dumps({"exp": int(time.time()) + TOKEN_TTL}).encode())
    return payload + "." + _sign(payload)


def _authorized(event):
    header = (event.get("headers") or {}).get("authorization", "")
    if not header.startswith("Bearer "):
        return False
    try:
        payload, sig = header[7:].split(".")
        if not hmac.compare_digest(sig, _sign(payload)):
            return False
        exp = json.loads(base64.urlsafe_b64decode(payload + "=" * (-len(payload) % 4)))["exp"]
        return exp > time.time()
    except Exception:
        return False


def _default(o):
    if isinstance(o, Decimal):
        return int(o)
    raise TypeError


def _resp(code, body):
    return {
        "statusCode": code,
        "headers": {"content-type": "application/json", "cache-control": "no-store"},
        "body": json.dumps(body, ensure_ascii=False, default=_default),
    }


def _body(event):
    try:
        data = json.loads(event.get("body") or "{}")
        return data if isinstance(data, dict) else {}
    except ValueError:
        return {}


# ---- 로그인 시도 제한 (실패가 누적되면 잠시 잠금) -------------------------------------
def _locked():
    item = TABLE.get_item(Key={"id": "_lock"}).get("Item") or {}
    return int(item.get("locked_until", 0)) > time.time()


def _fail():
    item = TABLE.get_item(Key={"id": "_lock"}).get("Item") or {}
    fails = int(item.get("fails", 0)) + 1
    locked_until = int(time.time()) + LOCK_SECONDS if fails >= MAX_FAILS else 0
    TABLE.update_item(
        Key={"id": "_lock"},
        UpdateExpression="SET fails = :f, locked_until = :l",
        ExpressionAttributeValues={":f": 0 if locked_until else fails, ":l": locked_until},
    )


def _reset_fails():
    TABLE.update_item(
        Key={"id": "_lock"},
        UpdateExpression="SET fails = :z, locked_until = :z",
        ExpressionAttributeValues={":z": 0},
    )


def _recipients():
    out, kwargs = [], {"TopicArn": TOPIC_ARN}
    while True:
        page = SNS.list_subscriptions_by_topic(**kwargs)
        for sub in page.get("Subscriptions", []):
            if sub.get("Protocol") != "email":
                continue
            pending = sub["SubscriptionArn"] == "PendingConfirmation"
            out.append({"email": sub["Endpoint"], "arn": sub["SubscriptionArn"], "status": "pending" if pending else "active"})
        if not page.get("NextToken"):
            break
        kwargs["NextToken"] = page["NextToken"]
    return sorted(out, key=lambda r: r["email"])


def handler(event, _context):
    route = event.get("routeKey", "")
    item_id = (event.get("pathParameters") or {}).get("id")

    # ---- 로그인 (인증 불필요) ----
    if route == "POST /api/admin/login":
        if _locked():
            return _resp(429, {"error": "시도가 너무 많습니다. 잠시 후 다시 시도해 주세요."})
        if not _stored().startswith("pbkdf2$"):
            return _resp(503, {"error": "관리자 비밀번호가 아직 설정되지 않았습니다."})
        password = str(_body(event).get("password") or "")[:200]
        if not _check_password(password):
            _fail()
            time.sleep(1)
            return _resp(401, {"error": "비밀번호가 올바르지 않습니다."})
        _reset_fails()
        return _resp(200, {"token": _issue_token(), "expires_in": TOKEN_TTL})

    # ---- 이하 모두 로그인 토큰 필요 ----
    if not _authorized(event):
        return _resp(401, {"error": "unauthorized"})

    if route == "GET /api/admin/inquiries":
        items, kwargs = [], {}
        while True:
            page = TABLE.scan(**kwargs)
            items.extend(i for i in page.get("Items", []) if not i["id"].startswith("_"))
            if "LastEvaluatedKey" not in page:
                break
            kwargs["ExclusiveStartKey"] = page["LastEvaluatedKey"]
        items.sort(key=lambda i: i.get("created_at", ""), reverse=True)
        return _resp(200, {"items": items})

    if route == "GET /api/admin/inquiries/{id}":
        item = TABLE.get_item(Key={"id": item_id}).get("Item")
        return _resp(200, item) if item and not item_id.startswith("_") else _resp(404, {"error": "not found"})

    if route == "PATCH /api/admin/inquiries/{id}":
        status = _body(event).get("status")
        if status not in STATUSES or item_id.startswith("_"):
            return _resp(400, {"error": "invalid"})
        TABLE.update_item(
            Key={"id": item_id},
            UpdateExpression="SET #s = :s",
            ConditionExpression="attribute_exists(id)",
            ExpressionAttributeNames={"#s": "status"},
            ExpressionAttributeValues={":s": status},
        )
        return _resp(200, {"ok": True})

    if route == "DELETE /api/admin/inquiries/{id}":
        if item_id.startswith("_"):
            return _resp(400, {"error": "invalid"})
        TABLE.delete_item(Key={"id": item_id})
        return _resp(200, {"ok": True})

    if route == "GET /api/admin/recipients":
        return _resp(200, {"items": _recipients()})

    if route == "POST /api/admin/recipients":
        email = str(_body(event).get("email") or "").strip().lower()
        if not EMAIL_RE.match(email) or len(email) > 120:
            return _resp(400, {"error": "이메일 형식이 올바르지 않습니다."})
        # 해당 주소로 구독 확인 메일이 발송되고, 본인이 링크를 눌러야 알림이 시작된다.
        SNS.subscribe(TopicArn=TOPIC_ARN, Protocol="email", Endpoint=email)
        return _resp(200, {"ok": True})

    if route == "DELETE /api/admin/recipients":
        email = ((event.get("queryStringParameters") or {}).get("email") or "").strip().lower()
        target = next((r for r in _recipients() if r["email"].lower() == email), None)
        if not target:
            return _resp(404, {"error": "not found"})
        if target["status"] == "pending":
            return _resp(409, {"error": "아직 확인 전인 주소입니다. 수신자가 확인하지 않으면 며칠 뒤 자동으로 사라집니다."})
        SNS.unsubscribe(SubscriptionArn=target["arn"])
        return _resp(200, {"ok": True})

    return _resp(404, {"error": "not found"})
