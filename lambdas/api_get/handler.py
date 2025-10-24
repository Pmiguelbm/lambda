import os
import json
from typing import Any, Dict
import boto3
from decimal import Decimal
from urllib.parse import unquote

AWS_ENDPOINT = os.getenv("AWS_ENDPOINT_URL", "http://localhost:4566")
ddb = boto3.resource("dynamodb", endpoint_url=AWS_ENDPOINT)

table = ddb.Table(os.getenv("DDB_TABLE", "files"))


def _json_default(obj):
    if isinstance(obj, Decimal):
        return int(obj) if obj % 1 == 0 else float(obj)
    return str(obj)


def _resp(status: int, body: Dict[str, Any]):
    return {
        "statusCode": status,
        "headers": {"Content-Type": "application/json"},
        "body": json.dumps(body, default=_json_default),
    }


def handler(event, context):
    path_params = event.get("pathParameters") or {}
    raw_id = path_params.get("id")
    pk = unquote(raw_id) if raw_id else None

    if not pk:
        return _resp(400, {"message": "Missing id path parameter"})

    resp = table.get_item(Key={"pk": pk})
    item = resp.get("Item")
    if not item:
        return _resp(404, {"message": "Not found"})

    return _resp(200, item)