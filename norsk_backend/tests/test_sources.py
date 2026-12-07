"""Shared sources: configuration by system admins (the secret never leaves the
server), who may see and use them, files passed through to S3 (an in-memory
fake here), recordings and chat attachments whose media is in a source."""

import datetime

import pytest
from botocore.exceptions import ClientError
from fastapi.testclient import TestClient

from app import sources, worker
from app.helpers import new_id, utc_now_iso
from app.main import app
from app.repository import membership_key, repo
from app.routes import recordings
from app.security import create_token
from tests.test_chat import PNG

client = TestClient(app)


class FakeBody:
    def __init__(self, data):
        self.data = data
        self.closed = False

    def iter_chunks(self, size):
        for i in range(0, len(self.data), size):
            yield self.data[i:i + size]

    def close(self):
        self.closed = True


class FakeS3:
    """The parts of boto3's S3 client that sources.py uses, for one bucket."""

    def __init__(self):
        self.objects = {}  # key -> (bytes, content type, metadata)
        self.uploads = {}
        self.part_sizes = []

    @staticmethod
    def missing(code="NoSuchKey"):
        return ClientError({"Error": {"Code": code}}, "op")

    def list_objects_v2(self, Bucket, Prefix="", MaxKeys=1000, ContinuationToken=None):
        keys = sorted(k for k in self.objects if k.startswith(Prefix))
        start = int(ContinuationToken or 0)
        page = keys[start:start + MaxKeys]
        now = datetime.datetime.now(datetime.timezone.utc)
        result = {"Contents": [{"Key": k, "Size": len(self.objects[k][0]), "LastModified": now} for k in page],
                  "IsTruncated": start + MaxKeys < len(keys)}
        if result["IsTruncated"]:
            result["NextContinuationToken"] = str(start + MaxKeys)
        return result

    def head_object(self, Bucket, Key):
        if Key not in self.objects:
            raise self.missing("404")
        data, content_type, meta = self.objects[Key]
        return {"ContentLength": len(data), "ContentType": content_type, "Metadata": meta}

    def get_object(self, Bucket, Key, Range=None):
        if Key not in self.objects:
            raise self.missing()
        data, content_type, _ = self.objects[Key]
        result = {"ContentType": content_type}
        if Range:
            start, _, end = Range[len("bytes="):].partition("-")
            start, end = int(start), int(end) if end else len(data) - 1
            if start >= len(data):
                raise self.missing("InvalidRange")
            result["ContentRange"] = f"bytes {start}-{end}/{len(data)}"
            data = data[start:end + 1]
        return {**result, "ContentLength": len(data), "Body": FakeBody(data)}

    def put_object(self, Bucket, Key, Body, ContentType, Metadata):
        self.objects[Key] = (bytes(Body), ContentType, Metadata)

    def create_multipart_upload(self, Bucket, Key, ContentType, Metadata):
        upload_id = new_id()
        self.uploads[upload_id] = {"parts": {}, "type": ContentType, "meta": Metadata}
        return {"UploadId": upload_id}

    def upload_part(self, Bucket, Key, UploadId, PartNumber, Body):
        self.uploads[UploadId]["parts"][PartNumber] = bytes(Body)
        self.part_sizes.append(len(Body))
        return {"ETag": f"e{PartNumber}"}

    def complete_multipart_upload(self, Bucket, Key, UploadId, MultipartUpload):
        upload = self.uploads.pop(UploadId)
        data = b"".join(upload["parts"][p["PartNumber"]] for p in MultipartUpload["Parts"])
        self.objects[Key] = (data, upload["type"], upload["meta"])

    def abort_multipart_upload(self, Bucket, Key, UploadId):
        self.uploads.pop(UploadId, None)

    def delete_object(self, Bucket, Key):
        self.objects.pop(Key, None)

    def generate_presigned_url(self, op, Params, ExpiresIn):
        return f"https://s3.test/{Params['Key']}?signed"

    def download_fileobj(self, bucket, key, out):
        out.write(self.objects[key][0])


@pytest.fixture
def s3(monkeypatch):
    fake = FakeS3()
    monkeypatch.setattr(sources, "client_for", lambda source: fake)
    monkeypatch.setattr(sources, "s3_client", lambda source: fake)
    return fake


def make_user(system_admin=False):
    user = {"id": new_id(), "email": f"{new_id()}@test.no", "password_hash": "-",
            "system_admin": system_admin, "enabled": True}
    repo.put("users", user["id"], user)
    return user, {"Authorization": "Bearer " + create_token(user)}


def make_group(*members, role="viewer"):
    group = {"id": new_id(), "name": "G" + new_id()[:4], "created_at": utc_now_iso(),
             "ai": {"provider": "openai", "model": "whisper-1", "monthly_audio_minutes_limit": None}}
    repo.put("groups", group["id"], group)
    for m in members:
        repo.put("memberships", membership_key(group["id"], m["id"]),
                 {"group_id": group["id"], "user_id": m["id"], "role": role, "enabled": True, "quota": {}})
    return group


def settings_for(*groups, **changes):
    return {"name": "Bucket", "endpoint_url": "https://acc.r2.cloudflarestorage.com", "access_key_id": "AK",
            "secret_access_key": "SECRET", "bucket": "b", "region": "auto", "addressing_style": "path",
            "groups": [g["id"] for g in groups], **changes}


def make_source(*groups):
    _, admin_h = make_user(system_admin=True)
    r = client.post("/api/admin/sources", headers=admin_h, json=settings_for(*groups))
    assert r.status_code == 200
    return r.json()


def upload(headers, sid, key, data=b"data", content_type="audio/mp4", **params):
    return client.put(f"/api/sources/{sid}/file", headers={**headers, "Content-Type": content_type},
                      params={"key": key, **params}, content=data)


def test_only_system_admins_configure_and_the_secret_stays_here(s3):
    _, admin_h = make_user(system_admin=True)
    member, member_h = make_user()
    group = make_group(member)

    assert client.post("/api/admin/sources", headers=member_h, json=settings_for(group)).status_code == 403
    assert client.post("/api/admin/sources", headers=admin_h,
                       json=settings_for(group, secret_access_key="")).status_code == 422
    assert client.post("/api/admin/sources", headers=admin_h, json=settings_for({"id": "nope"})).status_code == 422

    created = client.post("/api/admin/sources", headers=admin_h, json=settings_for(group)).json()
    assert "secret_access_key" not in created and created["has_secret"] is True
    listed = client.get("/api/admin/sources", headers=admin_h).json()
    assert all("secret_access_key" not in s for s in listed)

    # An empty secret keeps the saved one.
    r = client.put(f"/api/admin/sources/{created['id']}", headers=admin_h,
                   json=settings_for(group, name="Renamed", secret_access_key=""))
    assert r.json()["name"] == "Renamed"
    assert repo.get("sources", created["id"])["secret_access_key"] == "SECRET"

    assert client.post("/api/admin/sources/test", headers=admin_h,
                       json={**settings_for(group, secret_access_key=""), "id": created["id"]}).json() == {"ok": True, "error": None}

    assert client.delete(f"/api/admin/sources/{created['id']}", headers=member_h).status_code == 403
    assert client.delete(f"/api/admin/sources/{created['id']}", headers=admin_h).json() == {"deleted": True}


def test_members_see_the_sources_of_their_groups(s3):
    member, member_h = make_user()
    outsider, outsider_h = make_user()
    group, other = make_group(member), make_group(outsider)
    source = make_source(group, other)

    mine = [s for s in client.get("/api/me/sources", headers=member_h).json() if s["id"] == source["id"]]
    assert mine == [{"id": source["id"], "name": "Bucket", "groups": [{"id": group["id"], "name": group["name"]}]}]
    assert "secret_access_key" not in str(mine)

    third, third_h = make_user()
    assert source["id"] not in [s["id"] for s in client.get("/api/me/sources", headers=third_h).json()]
    assert client.get(f"/api/sources/{source['id']}/files", headers=third_h).status_code == 404


def test_files_pass_through_with_ranges_and_owner_rules(s3):
    alice, alice_h = make_user()
    bob, bob_h = make_user()
    group = make_group(alice, bob)
    sid = make_source(group)["id"]

    r = upload(alice_h, sid, "media/audio/Lesson.m4a", b"0123456789")
    assert r.json() == {"key": "media/audio/Lesson.m4a", "size": 10, "mime_type": "audio/mp4"}
    assert s3.objects["media/audio/Lesson.m4a"][2] == {"uploader-id": alice["id"]}
    assert upload(alice_h, sid, "media/audio/Lesson.m4a").status_code == 409
    assert upload(bob_h, sid, "media/audio/Lesson.m4a", overwrite="true").status_code == 403
    assert upload(alice_h, sid, "../x").status_code == 422
    assert upload(alice_h, sid, "/abs").status_code == 422

    listed = client.get(f"/api/sources/{sid}/files", headers=bob_h, params={"prefix": "media/audio/"}).json()
    assert [(i["key"], i["size"]) for i in listed["items"]] == [("media/audio/Lesson.m4a", 10)]
    assert listed["next_token"] is None

    whole = client.get(f"/api/sources/{sid}/file", headers=bob_h, params={"key": "media/audio/Lesson.m4a"})
    assert whole.status_code == 200 and whole.content == b"0123456789"
    assert whole.headers["content-type"] == "audio/mp4"
    part = client.get(f"/api/sources/{sid}/file", headers={**bob_h, "Range": "bytes=2-4"},
                      params={"key": "media/audio/Lesson.m4a"})
    assert part.status_code == 206 and part.content == b"234" and part.headers["content-range"] == "bytes 2-4/10"
    assert client.get(f"/api/sources/{sid}/file", headers=bob_h, params={"key": "nope"}).status_code == 404

    info = client.get(f"/api/sources/{sid}/file/info", headers=bob_h, params={"key": "media/audio/Lesson.m4a"}).json()
    assert info["size"] == 10 and info["uploader_id"] == alice["id"]

    assert client.delete(f"/api/sources/{sid}/file", headers=bob_h, params={"key": "media/audio/Lesson.m4a"}).status_code == 403
    assert client.delete(f"/api/sources/{sid}/file", headers=alice_h, params={"key": "media/audio/Lesson.m4a"}).json() == {"deleted": True}
    assert "media/audio/Lesson.m4a" not in s3.objects


def test_group_admins_may_delete_any_file_and_large_files_go_in_parts(s3):
    alice, alice_h = make_user()
    admin, admin_h = make_user()
    group = make_group(alice)
    repo.put("memberships", membership_key(group["id"], admin["id"]),
             {"group_id": group["id"], "user_id": admin["id"], "role": "admin", "enabled": True, "quota": {}})
    sid = make_source(group)["id"]

    big = bytes(range(256)) * (70 * 1024)  # 17.5 MB: two full parts and the rest
    assert upload(alice_h, sid, "media/videos/Trip.mp4", big, "video/mp4").json()["size"] == len(big)
    assert s3.objects["media/videos/Trip.mp4"][0] == big
    assert s3.part_sizes == [sources.PART_SIZE, sources.PART_SIZE, len(big) - 2 * sources.PART_SIZE]
    assert not s3.uploads

    assert upload(admin_h, sid, "media/videos/Trip.mp4", b"new", "video/mp4", overwrite="true").status_code == 200
    assert client.delete(f"/api/sources/{sid}/file", headers=admin_h, params={"key": "media/videos/Trip.mp4"}).json() == {"deleted": True}


def test_recording_with_media_in_a_shared_source(s3, monkeypatch):
    monkeypatch.setattr(recordings, "get_duration", lambda url: 3.0)
    member, member_h = make_user()
    group, other = make_group(member), make_group(member)
    sid = make_source(group)["id"]
    upload(member_h, sid, "media/audio/Hei.m4a", b"0123456789")
    body = {"name": "Hei", "language": "nb", "source_id": sid, "source_key": "media/audio/Hei.m4a",
            "media_kind": "audio", "mode": "manual", "start_ms": [0, 1000], "sentences": {"nb": ["Hei.", "Ha det."]}}

    assert client.post(f"/api/groups/{other['id']}/recordings", headers=member_h, json=body).status_code == 422
    assert client.post(f"/api/groups/{group['id']}/recordings", headers=member_h,
                       json={**body, "source_key": "media/audio/missing.m4a"}).status_code == 422
    r = client.post(f"/api/groups/{group['id']}/recordings", headers=member_h, json=body)
    assert r.status_code == 202
    rid = r.json()["id"]
    entry = repo.get("recordings", rid)["audio"]["nb"]
    assert entry["source_id"] == sid and entry["size_bytes"] == 10 and entry["mime_type"] == "audio/mp4"

    played = client.get(f"/api/recordings/{rid}/audio/nb", headers={**member_h, "Range": "bytes=0-3"})
    assert played.status_code == 206 and played.content == b"0123"

    # The worker transcribes from a temporary copy.
    seen = {}

    def fake_transcribe(path, provider, model, language):
        seen["data"] = path.read_bytes()
        return [{"text": "Hei.", "start_ms": 0, "end_ms": 900}]

    monkeypatch.setattr(worker, "transcribe", fake_transcribe)
    recording = repo.get("recordings", rid)
    recording["audio"]["nb"].update(status="pending", timing="ai")
    repo.put("recordings", rid, recording)
    assert worker.run_once()
    assert seen["data"] == b"0123456789"
    assert repo.get("recordings", rid)["audio"]["nb"]["status"] == "ready"


def test_recording_keeps_its_words_audio(s3, monkeypatch):
    monkeypatch.setattr(recordings, "get_duration", lambda url: 3.0)
    member, member_h = make_user()
    group, other = make_group(member, role="uploader"), make_group(member)
    sid, other_sid = make_source(group)["id"], make_source(other)["id"]
    upload(member_h, sid, "media/audio/Hei.m4a", b"0123456789")
    upload(member_h, sid, "media/audio/Ord/nb.m4a", b"0123")
    upload(member_h, sid, "media/audio/Ord/uk.m4a", b"01234")
    words = {"nb": {"source_id": sid, "source_key": "media/audio/Ord/nb.m4a", "file_name": "nb.m4a",
                    "timings": {"hei": [550, 936], "ha": [1436, 1954]}}}
    body = {"name": "Hei", "language": "nb", "source_id": sid, "source_key": "media/audio/Hei.m4a",
            "media_kind": "audio", "mode": "manual", "start_ms": [0, 1000],
            "sentences": {"nb": ["Hei.", "Ha det."]}, "words": words}
    url = f"/api/groups/{group['id']}/recordings"

    def post(**changes):
        return client.post(url, headers=member_h, json={**body, **changes})

    # A words audio elsewhere, missing, or with bad timings is refused; so are words without own texts.
    assert post(words={"nb": {**words["nb"], "source_id": other_sid}}).status_code == 422
    assert post(words={"nb": {**words["nb"], "source_key": "media/audio/none.m4a"}}).status_code == 422
    assert post(words={"nb": {**words["nb"], "timings": {"hei": [900, 900]}}}).status_code == 422
    assert post(words={"xx": words["nb"]}).status_code == 422
    assert post(mode="ai", start_ms=None, sentences=None).status_code in (403, 422)

    r = post()
    assert r.status_code == 202
    rid = r.json()["id"]
    got = client.get(f"/api/recordings/{rid}", headers=member_h).json()
    assert got["words"]["nb"] == {"source_id": sid, "source_key": "media/audio/Ord/nb.m4a", "file_name": "nb.m4a",
                                  "mime_type": "audio/mp4", "size_bytes": 4,
                                  "timings": {"hei": [550, 936], "ha": [1436, 1954]}}
    assert got["size_bytes"] >= 10 + 4
    played = client.get(f"/api/recordings/{rid}/words/nb", headers=member_h)
    assert played.status_code == 200 and played.content == b"0123"
    assert client.get(f"/api/recordings/{rid}/words/uk", headers=member_h).status_code == 404
    stranger, stranger_h = make_user()
    assert client.get(f"/api/recordings/{rid}/words/nb", headers=stranger_h).status_code in (403, 404)

    # Adding a language adds its words audio and keeps the others.
    uk = {"source_id": sid, "source_key": "media/audio/Ord/uk.m4a", "timings": {"привіт": [100, 600]}}
    r = client.put(f"/api/recordings/{rid}/audio/uk", headers=member_h, json={
        "source_id": sid, "source_key": "media/audio/Hei.m4a", "media_kind": "audio", "mode": "manual",
        "start_ms": [0, 1000], "sentences": {"uk": ["Привіт.", "Бувай."]}, "words": {"uk": uk}})
    assert r.status_code == 202
    assert set(repo.get("recordings", rid)["words"]) == {"nb", "uk"}


def test_recording_keeps_its_word_translations(s3, monkeypatch):
    monkeypatch.setattr(recordings, "get_duration", lambda url: 3.0)
    member, member_h = make_user()
    group = make_group(member, role="uploader")
    sid = make_source(group)["id"]
    upload(member_h, sid, "media/audio/Hei.m4a", b"0123456789")
    body = {"name": "Hei", "language": "nb", "source_id": sid, "source_key": "media/audio/Hei.m4a",
            "media_kind": "audio", "mode": "manual", "start_ms": [0, 1000],
            "sentences": {"nb": ["Hei.", "Ha det."]},
            "word_translations": {"no_uk": {"Hei": " привіт ", "ha": "мати, мати при собі", "det": ""}}}
    url = f"/api/groups/{group['id']}/recordings"

    def post(**changes):
        return client.post(url, headers=member_h, json={**body, **changes})

    # Unknown languages, a pair that isn't two languages, or a language into itself are refused.
    assert post(word_translations={"nb_xx": {"hei": "x"}}).status_code == 422
    assert post(word_translations={"nb": {"hei": "x"}}).status_code == 422
    assert post(word_translations={"nb_nb": {"hei": "x"}}).status_code == 422

    r = post()
    assert r.status_code == 202
    rid = r.json()["id"]
    got = client.get(f"/api/recordings/{rid}", headers=member_h).json()
    # Aliases resolved, words in lower case, empty translations left out.
    assert got["word_translations"] == {"nb_uk": {"hei": "привіт", "ha": "мати, мати при собі"}}

    # Adding a language adds its pairs and replaces the same ones.
    r = client.put(f"/api/recordings/{rid}/audio/uk", headers=member_h, json={
        "source_id": sid, "source_key": "media/audio/Hei.m4a", "media_kind": "audio", "mode": "manual",
        "start_ms": [0, 1000], "sentences": {"uk": ["Привіт.", "Бувай."]},
        "word_translations": {"uk_nb": {"привіт": "hei"}}})
    assert r.status_code == 202
    assert set(repo.get("recordings", rid)["word_translations"]) == {"nb_uk", "uk_nb"}


def test_chat_attachments_in_the_groups_source(s3):
    a, a_h = make_user()
    b, b_h = make_user()
    for h in (a_h, b_h):
        client.put("/api/chat/profile", headers=h, json={"displayName": "Pers", "photo": PNG})
    group, other = make_group(a, b), make_group(a)
    sid, other_sid = make_source(group)["id"], make_source(other)["id"]
    cid = f"g-{group['id']}"
    upload(a_h, sid, "chat/x/cat.jpg", b"jpeg", "image/jpeg")
    attachment = {"kind": "picture", "name": "cat.jpg", "sourceId": sid, "key": "chat/x/cat.jpg", "mimeType": "image/jpeg"}

    def post(attachments):
        return client.post(f"/api/chat/conversations/{cid}/messages", headers=a_h, json={"text": "", "attachments": attachments})

    sent = post([attachment]).json()["attachments"][0]
    assert sent == {"kind": "picture", "name": "cat.jpg", "sourceId": sid, "key": "chat/x/cat.jpg", "mimeType": "image/jpeg"}
    assert post([{**attachment, "sourceId": other_sid}]).status_code == 422
    assert post([{**attachment, "key": "../x"}]).status_code == 422
    assert client.get(f"/api/sources/{sid}/file", headers=b_h, params={"key": "chat/x/cat.jpg"}).content == b"jpeg"


def test_keys_are_checked():
    for good in ("a", "media/audio/Lesson 1.m4a", "document/pdf/Ærlig.pdf"):
        assert sources.check_key(good) == good
    for bad in ("", "/a", "a//b", "a/../b", "./a", "a\x00b", "x" * 1025):
        with pytest.raises(Exception):
            sources.check_key(bad)
    assert sources.check_prefix("media/audio/") == "media/audio/"
    assert sources.check_prefix("") == ""
