"""공개 문의 접수 Lambda: 검증 → DynamoDB 저장 → 관리자 알림(링크만)."""
import base64
import datetime
import json
import os
import re
import time
import uuid

import boto3

TABLE = boto3.resource("dynamodb").Table(os.environ["TABLE"])
SNS = boto3.client("sns")
TOPIC_ARN = os.environ["TOPIC_ARN"]
ADMIN_URL = os.environ["ADMIN_URL"]
RETENTION_DAYS = int(os.environ.get("RETENTION_DAYS", "365"))

EMAIL_RE = re.compile(r"^[^@\s]{1,64}@[^@\s]+\.[^@\s]+$")
PHONE_RE = re.compile(r"^[0-9+\-\s()]{7,20}$")
KST = datetime.timezone(datetime.timedelta(hours=9))


def _resp(code, body):
    return {
        "statusCode": code,
        "headers": {"content-type": "application/json"},
        "body": json.dumps(body, ensure_ascii=False),
    }


def _clean(value, limit):
    return value.strip()[:limit] if isinstance(value, str) else ""


def handler(event, _context):
    raw = event.get("body") or "{}"
    if event.get("isBase64Encoded"):
        raw = base64.b64decode(raw).decode("utf-8")
    try:
        data = json.loads(raw)
    except ValueError:
        return _resp(400, {"error": "잘못된 요청입니다."})
    if not isinstance(data, dict):
        return _resp(400, {"error": "잘못된 요청입니다."})

    # 허니팟: 사람에게는 보이지 않는 칸. 채워져 있으면 봇이므로 조용히 성공 처리
    if _clean(data.get("website"), 100):
        return _resp(200, {"ok": True})

    name = _clean(data.get("name"), 50)
    phone = _clean(data.get("phone"), 20)
    email = _clean(data.get("email"), 120)
    if not name or not PHONE_RE.match(phone) or not EMAIL_RE.match(email):
        return _resp(400, {"error": "성명, 연락처, 이메일을 올바르게 입력해 주세요."})

    now = datetime.datetime.now(KST)
    item = {
        "id": uuid.uuid4().hex,
        "created_at": now.isoformat(timespec="seconds"),
        "status": "new",
        "name": name,
        "company": _clean(data.get("company"), 100),
        "phone": phone,
        "email": email,
        "product": _clean(data.get("product"), 50),
        "message": _clean(data.get("message"), 3000),
        "expires_at": int(time.time()) + RETENTION_DAYS * 86400,
    }
    TABLE.put_item(Item=item)

    # 알림에는 개인정보를 넣지 않고 관리자 페이지 링크만 보낸다.
    try:
        SNS.publish(
            TopicArn=TOPIC_ARN,
            Subject="[유니탑이앤씨] 새 문의가 접수되었습니다",
            Message=f"홈페이지에 새 문의가 접수되었습니다.\n\n관리자 페이지에서 확인하세요:\n{ADMIN_URL}\n",
        )
    except Exception as exc:  # 알림 실패가 접수 실패가 되면 안 된다.
        print("sns publish failed:", exc)

    return _resp(200, {"ok": True})
