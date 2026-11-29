"""
Shared sources (see sources.py): their configuration by system admins, and the
file operations members of their groups use for Media, Documents, Records and
Chat attachments. Files pass through this server and are never kept here.
"""

from fastapi import APIRouter, Depends, Header, Request
from starlette.concurrency import run_in_threadpool

from .. import sources
from ..config import settings
from ..helpers import fail, new_id, utc_now_iso
from ..repository import repo
from ..schemas import SourceRequest, SourceTestRequest
from ..security import current_user, require_system_admin

router = APIRouter()

MAX_PAGE = 1000


# --- System admin: configuration ---------------------------------------------------------

def _check_groups(groups: list[str]) -> list[str]:
    unique = list(dict.fromkeys(groups))
    for gid in unique:
        if not repo.get("groups", gid):
            fail(422, f"Unknown group: {gid}")
    return unique


def _fields(data: SourceRequest) -> dict:
    return {
        "name": data.name.strip(),
        "endpoint_url": data.endpoint_url.strip().rstrip("/"),
        "access_key_id": data.access_key_id.strip(),
        "bucket": data.bucket.strip(),
        "region": data.region.strip() or "auto",
        "addressing_style": data.addressing_style,
        "groups": _check_groups(data.groups),
    }


@router.get("/api/admin/sources")
def list_sources(user=Depends(current_user)):
    """Every shared source, without the secret keys."""
    require_system_admin(user)
    return sorted((sources.admin_view(s) for s in repo.list("sources")), key=lambda s: s["name"].lower())


@router.post("/api/admin/sources")
def create_source(data: SourceRequest, user=Depends(current_user)):
    require_system_admin(user)
    if not data.secret_access_key.strip():
        fail(422, "The secret access key is required")
    now = utc_now_iso()
    source = {"id": new_id(), **_fields(data), "secret_access_key": data.secret_access_key.strip(),
              "created_at": now, "updated_at": now}
    repo.put("sources", source["id"], source)
    return sources.admin_view(source)


@router.put("/api/admin/sources/{sid}")
def update_source(sid: str, data: SourceRequest, user=Depends(current_user)):
    """Change a source; an empty secret keeps the saved one."""
    require_system_admin(user)
    source = sources.get_source(sid)
    source.update(_fields(data), updated_at=utc_now_iso())
    if data.secret_access_key.strip():
        source["secret_access_key"] = data.secret_access_key.strip()
    repo.put("sources", sid, source)
    return sources.admin_view(source)


@router.delete("/api/admin/sources/{sid}")
def delete_source(sid: str, user=Depends(current_user)):
    """Forget the source. The files stay in the bucket."""
    require_system_admin(user)
    sources.get_source(sid)
    repo.delete("sources", sid)
    return {"deleted": True}


@router.post("/api/admin/sources/test")
def test_source(data: SourceTestRequest, user=Depends(current_user)):
    """Whether the bucket can be listed with these settings."""
    require_system_admin(user)
    secret = data.secret_access_key.strip()
    if not secret and data.id:
        secret = sources.get_source(data.id).get("secret_access_key", "")
    if not secret:
        fail(422, "The secret access key is required")
    source = {**_fields(data.model_copy(update={"groups": []})), "id": data.id or "test", "secret_access_key": secret}
    error = sources.check_connection(source)
    return {"ok": error is None, "error": error}


# --- Members: files ---------------------------------------------------------------------------

@router.get("/api/me/sources")
def my_sources(user=Depends(current_user)):
    """The shared sources of the user's groups (all of them for system admins),
    each with those of its groups the user belongs to."""
    result = [sources.member_view(user, s) for s in repo.list("sources")]
    return sorted((s for s in result if s["groups"]), key=lambda s: s["name"].lower())


@router.get("/api/sources/{sid}/files")
def list_files(sid: str, prefix: str = "", token: str | None = None, limit: int = MAX_PAGE,
               user=Depends(current_user)):
    """One page of the files whose key starts with `prefix`; `next_token` gives the next page."""
    source = sources.require_source(user, sid)
    sources.check_prefix(prefix)
    return sources.list_files(source, prefix, token, max(1, min(limit, MAX_PAGE)))


@router.get("/api/sources/{sid}/file/info")
def file_info(sid: str, key: str, user=Depends(current_user)):
    """Size, media type and uploader of one file (404 when there is none)."""
    source = sources.require_source(user, sid)
    info = sources.file_info(source, sources.check_key(key))
    if info is None:
        fail(404, "File not found")
    return info


@router.get("/api/sources/{sid}/file")
def download_file(sid: str, key: str, user=Depends(current_user),
                  range_header: str | None = Header(None, alias="Range")):
    """The file itself, streamed (with Range support for players)."""
    source = sources.require_source(user, sid)
    return sources.stream_file(source, sources.check_key(key), range_header)


@router.put("/api/sources/{sid}/file")
async def upload_file(sid: str, key: str, request: Request, overwrite: bool = False,
                      user=Depends(current_user)):
    """Stores the request body as `key`, passing it on to the bucket while it
    arrives. An existing file is replaced only with `overwrite`, and only by
    those who may delete it (409 / 403 otherwise)."""
    source = await run_in_threadpool(sources.require_source, user, sid)
    sources.check_key(key)
    existing = await run_in_threadpool(sources.file_info, source, key)
    if existing is not None:
        if not overwrite:
            fail(409, "A file with this name already exists")
        if not await run_in_threadpool(sources.may_manage_file, user, source, existing.get("uploader_id")):
            fail(403, "Only its uploader or an admin may replace this file")
    content_type = (request.headers.get("content-type") or "application/octet-stream").split(";")[0].strip()
    size = await sources.upload_stream(source, key, request.stream(), content_type, user["id"],
                                       settings.source_upload_max_mb * 1024 * 1024)
    return {"key": key, "size": size, "mime_type": content_type}


@router.delete("/api/sources/{sid}/file")
def delete_file(sid: str, key: str, user=Depends(current_user)):
    """Deletes a file: its uploader, the admins of the source's groups and system admins."""
    source = sources.require_source(user, sid)
    info = sources.file_info(source, sources.check_key(key))
    if info is None:
        return {"deleted": False}
    if not sources.may_manage_file(user, source, info.get("uploader_id")):
        fail(403, "Only its uploader or an admin may delete this file")
    sources.delete_file(source, key)
    return {"deleted": True}
