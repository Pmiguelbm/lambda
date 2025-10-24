import os
import json
from typing import Any, Dict
import boto3
from boto3.dynamodb.conditions import Attr
from decimal import Decimal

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
    params = (event.get("queryStringParameters") or {})
    limit = int(params.get("limit", 100))
    if limit > 100:
        limit = 100

    status = params.get("status")
    from_ts = params.get("from")
    to_ts = params.get("to")
    next_token = params.get("nextToken")

    filter_expr = None
    if status:
        filter_expr = Attr("status").eq(status)
    # processedAt filter if provided (lexicographical since ISO8601 UTC)
    if from_ts and to_ts:
        expr = Attr("processedAt").between(from_ts, to_ts)
        filter_expr = expr if filter_expr is None else (filter_expr & expr)
    elif from_ts:
        expr = Attr("processedAt").gte(from_ts)
        filter_expr = expr if filter_expr is None else (filter_expr & expr)
    elif to_ts:
        expr = Attr("processedAt").lte(to_ts)
        filter_expr = expr if filter_expr is None else (filter_expr & expr)

    scan_kwargs: Dict[str, Any] = {"Limit": limit}
    if filter_expr is not None:
        scan_kwargs["FilterExpression"] = filter_expr

    if next_token:
        try:
            scan_kwargs["ExclusiveStartKey"] = json.loads(next_token)
        except Exception:
            pass

    resp = table.scan(**scan_kwargs)
    items = resp.get("Items", [])
    lek = resp.get("LastEvaluatedKey")

    return _resp(200, {"items": items, "nextToken": json.dumps(lek, default=_json_default) if lek else None})