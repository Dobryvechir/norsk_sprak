"""
Shared sources: S3-compatible buckets (Cloudflare R2, Backblaze B2, AWS S3,
MinIO, ...) that a system admin configures for one or more groups.

The app shows each user "Local", their own private sources (which the app uses
directly, never through us) and the shared sources of the groups they belong
to. A shared source's credentials never leave this server: every operation on
it goes through the endpoints in routes/sources.py, which pass the files
through without keeping them here.

Stored in the repository as kind "sources":

    {"id", "name",
     "endpoint_url":      "https://<account>.r2.cloudflarestorage.com",
     "access_key_id":     "...",
     "secret_access_key": "...",          (never sent to clients)
     "bucket":            "myapp-production",
     "region":            "auto" or e.g. "eu-central-003",
     "addressing_style":  "path" or "virtual",
     "groups":            [group ids that may use it],
     "created_at", "updated_at"}

Files are addressed by their key in the bucket (e.g. "media/audio/Lesson 1.m4a").
A file uploaded through us carries its uploader's id in the object metadata
("uploader-id"), which decides who may delete or replace it.
"""

import pathlib
import tempfile
import threading
from contextlib import contextmanager
from typing import AsyncIterator

from fastapi.responses import Response, StreamingResponse
from starlette.background import BackgroundTask
from starlette.concurrency import run_in_threadpool

from .config import settings
from .helpers import fail
from .repository import membership_key, repo
from .security import ADMIN

MAX_KEY_LENGTH = 1024
# Multipart parts: S3 needs at least 5 MB per part (but the last), and R2 needs
# all parts but the last to be the same size.
PART_SIZE = 8 * 1024 * 1024
CHUNK_SIZE = 1024 * 1024
UPLOADER_META = "uploader-id"
NOT_FOUND_CODES = {"404", "NoSuchKey", "NotFound"}

_clients: dict = {}
_clients_lock = threading.Lock()


# --- Keys ---------------------------------------------------------------------------

def check_key(key: str) -> str:
    """Fail with 422 unless `key` is a plain relative file key: no leading slash,
    no empty, "." or ".." parts, no control characters."""
    if (not key or len(key) > MAX_KEY_LENGTH or key.startswith("/")
            or any(ord(c) < 32 or c == "\x7f" for c in key)
            or any(part in ("", ".", "..") for part in key.split("/"))):
        fail(422, "Invalid file key")
    return key


def check_prefix(prefix: str) -> str:
    """A listing prefix: empty, or a key, optionally ending with "/"."""
    if prefix:
        check_key(prefix[:-1] if prefix.endswith("/") else prefix)
    return prefix


# --- Access -----------------------------------------------------------------------------

def get_source(sid: str) -> dict:
    source = repo.get("sources", sid)
    if not source:
        fail(404, "Source not found")
    return source


def user_group_ids(user, source) -> list[str]:
    """The source's groups the user may use it for: all of them for a system
    admin, else those where the user has an enabled membership."""
    groups = [g for g in source.get("groups", []) if repo.get("groups", g)]
    if user.get("system_admin"):
        return groups
    result = []
    for gid in groups:
        membership = repo.get("memberships", membership_key(gid, user["id"]))
        if membership and membership.get("enabled", True):
            result.append(gid)
    return result


def require_source(user, sid: str) -> dict:
    """The source, if the user belongs to one of its groups; else 404 (so it
    doesn't tell others that it exists)."""
    source = repo.get("sources", sid)
    if not source or not user_group_ids(user, source):
        fail(404, "Source not found")
    return source


def may_manage_file(user, source, uploader_id: str | None) -> bool:
    """Who may delete or replace a file: its uploader, system admins and the
    admins of the source's groups."""
    if user.get("system_admin") or (uploader_id and uploader_id == user["id"]):
        return True
    for gid in source.get("groups", []):
        membership = repo.get("memberships", membership_key(gid, user["id"]))
        if membership and membership.get("enabled", True) and membership["role"] == ADMIN:
            return True
    return False


def member_view(user, source) -> dict:
    """What a member sees: the name and their groups that use it."""
    groups = []
    for gid in user_group_ids(user, source):
        group = repo.get("groups", gid)
        groups.append({"id": gid, "name": group["name"] if group else gid})
    return {"id": source["id"], "name": source["name"], "groups": groups}


def admin_view(source) -> dict:
    """Everything but the secret, for the system admin's list."""
    view = {k: v for k, v in source.items() if k != "secret_access_key"}
    view["has_secret"] = bool(source.get("secret_access_key"))
    return view


# --- Client ------------------------------------------------------------------------------

def s3_client(source):
    """A boto3 S3 client for the source's endpoint, bucket style and region."""
    import boto3
    from botocore.config import Config

    config = Config(
        signature_version="s3v4",
        s3={"addressing_style": source.get("addressing_style") or "path"},
        retries={"max_attempts": 3, "mode": "standard"},
        connect_timeout=15,
        read_timeout=120,
        # Newer boto3 adds CRC checksums that not every S3-compatible service accepts.
        request_checksum_calculation="when_required",
        response_checksum_validation="when_required",
    )
    return boto3.client(
        "s3",
        endpoint_url=source.get("endpoint_url") or None,
        aws_access_key_id=source["access_key_id"],
        aws_secret_access_key=source["secret_access_key"],
        region_name=source.get("region") or "us-east-1",
        config=config,
    )


def client_for(source):
    """A cached client per source version (a changed source gets a new one)."""
    cache_key = (source["id"], source.get("updated_at"))
    with _clients_lock:
        client = _clients.get(cache_key)
        if client is None:
            for old in [k for k in _clients if k[0] == source["id"]]:
                del _clients[old]
            client = _clients[cache_key] = s3_client(source)
        return client


def error_code(e: Exception) -> str:
    response = getattr(e, "response", None) or {}
    return str((response.get("Error") or {}).get("Code") or "")


@contextmanager
def storage_errors():
    """Turns errors from the storage service into a 502 with a short reason."""
    from botocore.exceptions import BotoCoreError, ClientError

    try:
        yield
    except ClientError as e:
        code = error_code(e)
        if code in NOT_FOUND_CODES:
            fail(404, "File not found")
        fail(502, f"Storage error: {code or e}")
    except BotoCoreError as e:
        fail(502, f"Storage error: {e}")


# --- Operations ------------------------------------------------------------------------------

def check_connection(source) -> str | None:
    """None when the bucket can be listed with these settings, else why not."""
    try:
        s3_client(source).list_objects_v2(Bucket=source["bucket"], MaxKeys=1)
        return None
    except Exception as e:  # any failure is reported to the admin, not raised
        return error_code(e) or str(e)


def list_files(source, prefix: str, token: str | None = None, limit: int = 1000) -> dict:
    """One page of the files whose key starts with `prefix`, by key."""
    params = {"Bucket": source["bucket"], "Prefix": prefix, "MaxKeys": limit}
    if token:
        params["ContinuationToken"] = token
    with storage_errors():
        r = client_for(source).list_objects_v2(**params)
    items = [{"key": o["Key"], "size": o.get("Size", 0),
              "modified": o["LastModified"].isoformat() if o.get("LastModified") else None}
             for o in r.get("Contents", []) if not o["Key"].endswith("/")]
    return {"items": items, "next_token": r.get("NextContinuationToken") if r.get("IsTruncated") else None}


def file_info(source, key: str) -> dict | None:
    """The file's size, type and uploader, or None when there is no such file."""
    from botocore.exceptions import ClientError

    with storage_errors():
        try:
            r = client_for(source).head_object(Bucket=source["bucket"], Key=key)
        except ClientError as e:
            if error_code(e) in NOT_FOUND_CODES:
                return None
            raise
    modified = r.get("LastModified")
    return {"key": key, "size": r.get("ContentLength", 0), "mime_type": r.get("ContentType"),
            "modified": modified.isoformat() if modified else None,
            "uploader_id": (r.get("Metadata") or {}).get(UPLOADER_META)}


def delete_file(source, key: str):
    with storage_errors():
        client_for(source).delete_object(Bucket=source["bucket"], Key=key)


def presigned_url(source, key: str, seconds: int = 3600) -> str:
    """A temporary link for our own tools (ffprobe); never given to clients."""
    with storage_errors():
        return client_for(source).generate_presigned_url(
            "get_object", Params={"Bucket": source["bucket"], "Key": key}, ExpiresIn=seconds)


def download_to_temp(source, key: str) -> pathlib.Path:
    """A temporary copy in data/temp (for the transcription worker). The caller deletes it."""
    temp_dir = pathlib.Path(settings.data_dir) / "temp"
    temp_dir.mkdir(parents=True, exist_ok=True)
    fd, name = tempfile.mkstemp(dir=temp_dir)
    path = pathlib.Path(name)
    try:
        with open(fd, "wb") as out:
            client_for(source).download_fileobj(source["bucket"], key, out)
    except BaseException:
        path.unlink(missing_ok=True)
        raise
    return path


def stream_file(source, key: str, range_header: str | None = None, mime_type: str | None = None) -> Response:
    """The file passed through to the client, honouring a Range header."""
    from botocore.exceptions import ClientError

    params = {"Bucket": source["bucket"], "Key": key}
    if range_header and range_header.startswith("bytes="):
        params["Range"] = range_header
    with storage_errors():
        try:
            r = client_for(source).get_object(**params)
        except ClientError as e:
            if error_code(e) == "InvalidRange":
                return Response(status_code=416)
            raise
    body = r["Body"]
    headers = {"accept-ranges": "bytes"}
    if r.get("ContentLength") is not None:
        headers["content-length"] = str(r["ContentLength"])
    if r.get("ContentRange"):
        headers["content-range"] = r["ContentRange"]
    content_type = r.get("ContentType") or ""
    if mime_type and (not content_type or content_type.startswith(("application/octet-stream", "binary/"))):
        content_type = mime_type
    headers["content-type"] = content_type or "application/octet-stream"
    return StreamingResponse(body.iter_chunks(CHUNK_SIZE), status_code=206 if r.get("ContentRange") else 200,
                             headers=headers, background=BackgroundTask(body.close))


async def upload_stream(source, key: str, chunks: AsyncIterator[bytes], content_type: str,
                        uploader_id: str, max_bytes: int) -> int:
    """Stores what `chunks` yields as `key`, passing it on in parts as it arrives
    (nothing is written to this server's disk). Returns the size in bytes;
    fails with 413 past `max_bytes`."""
    client = client_for(source)
    common = {"Bucket": source["bucket"], "Key": key}
    extra = {"ContentType": content_type, "Metadata": {UPLOADER_META: uploader_id}}
    buffer = bytearray()
    total = 0
    upload_id = None
    parts = []

    async def send_part(data: bytes):
        nonlocal upload_id
        if upload_id is None:
            upload_id = (await run_in_threadpool(client.create_multipart_upload, **common, **extra))["UploadId"]
        number = len(parts) + 1
        r = await run_in_threadpool(client.upload_part, **common, UploadId=upload_id, PartNumber=number, Body=data)
        parts.append({"ETag": r["ETag"], "PartNumber": number})

    try:
        with storage_errors():
            async for chunk in chunks:
                total += len(chunk)
                if total > max_bytes:
                    fail(413, f"The file is larger than {max_bytes // (1024 * 1024)} MB")
                buffer += chunk
                while len(buffer) >= PART_SIZE:
                    part = bytes(buffer[:PART_SIZE])
                    del buffer[:PART_SIZE]
                    await send_part(part)
            if upload_id is None:
                await run_in_threadpool(client.put_object, **common, **extra, Body=bytes(buffer))
            else:
                if buffer:
                    await send_part(bytes(buffer))
                await run_in_threadpool(client.complete_multipart_upload, **common, UploadId=upload_id,
                                        MultipartUpload={"Parts": parts})
    except BaseException:
        if upload_id is not None:
            try:
                await run_in_threadpool(client.abort_multipart_upload, **common, UploadId=upload_id)
            except Exception:
                pass  # the bucket's lifecycle rules clean up what is left
        raise
    return total
