import os
import json
import hashlib
import datetime
import boto3

s3 = boto3.client("s3", endpoint_url=os.getenv("AWS_ENDPOINT_URL", "http://localhost:4566"))
ddb = boto3.resource("dynamodb", endpoint_url=os.getenv("AWS_ENDPOINT_URL", "http://localhost:4566"))

table_name = os.getenv("DDB_TABLE", "files")
raw_bucket = os.getenv("RAW_BUCKET", "ingestor-raw")
processed_bucket = os.getenv("PROCESSED_BUCKET", "ingestor-processed")

table = ddb.Table(table_name)


def _sha256_stream(bucket: str, key: str) -> str:
    obj = s3.get_object(Bucket=bucket, Key=key)
    hasher = hashlib.sha256()
    body = obj["Body"]
    while True:
        chunk = body.read(8192)
        if not chunk:
            break
        hasher.update(chunk)
    return hasher.hexdigest()


def handler(event, context):
    # S3 put event
    records = event.get("Records", [])
    if not records:
        return {"statusCode": 400, "body": json.dumps({"message": "No records"})}

    # Process records sequentially; typical flow is single object
    results = []
    for rec in records:
        s3e = rec.get("s3", {})
        bucket = s3e.get("bucket", {}).get("name")
        key = s3e.get("object", {}).get("key")
        if not bucket or not key:
            results.append({"ok": False, "error": "Missing bucket/key"})
            continue

        # Read metadata
        head = s3.head_object(Bucket=bucket, Key=key)
        size = head.get("ContentLength")
        etag = head.get("ETag", "").replace('"', '')
        content_type = head.get("ContentType")

        # Compute checksum
        checksum = _sha256_stream(bucket, key)

        pk = f"file#{key}"
        now = datetime.datetime.utcnow().isoformat() + "Z"

        # Create/Update item with RAW status
        table.put_item(
            Item={
                "pk": pk,
                "bucket": bucket,
                "key": key,
                "size": int(size) if size is not None else None,
                "etag": etag,
                "status": "RAW",
                "processedAt": None,
                "contentType": content_type,
                "checksum": checksum,
            }
        )

        # Move (copy+delete) to processed bucket
        s3.copy_object(
            Bucket=processed_bucket,
            Key=key,
            CopySource={"Bucket": bucket, "Key": key},
            MetadataDirective="COPY",
            ContentType=content_type,
        )
        s3.delete_object(Bucket=bucket, Key=key)

        processed_at = datetime.datetime.utcnow().isoformat() + "Z"

        # Update item to PROCESSED
        table.update_item(
            Key={"pk": pk},
            UpdateExpression=(
                "SET #b = :b, #s = :s, #p = :p"
            ),
            ExpressionAttributeNames={
                "#b": "bucket",
                "#s": "status",
                "#p": "processedAt",
            },
            ExpressionAttributeValues={
                ":b": processed_bucket,
                ":s": "PROCESSED",
                ":p": processed_at,
            },
        )

        results.append({
            "ok": True,
            "pk": pk,
            "bucket": processed_bucket,
            "key": key,
            "checksum": checksum,
        })

    return {"statusCode": 200, "body": json.dumps({"results": results})}