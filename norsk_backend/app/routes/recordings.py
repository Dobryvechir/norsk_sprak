"""
Recording endpoints: create, add a language, list, read, play audio, edit
sentences, delete, and (re)queue transcription.

A recording has a name and, per language, an audio and sentences:

    "audio":     {"nb": {"drive_id": ..., "timing": "ai", "status": "ready",
                         "start_ms": [0, 1450], "end_ms": [1440, 2750], ...},
                  "en": {...}}
    "sentences": {"nb": ["Hei.", "Hvordan har du det?"],
                  "en": ["Hi.", "How are you?"]}

Neither map has to contain every language, and a language can have sentences
without audio (a translation). Sentence i means the same sentence in every
language; audio[lang]["start_ms"][i] / ["end_ms"][i] is where it is spoken in
that language's audio.

Audio is an audio or video file saved through Media in a shared source of
the group (an S3 bucket, see sources.py), referred to by "source_id" and
"source_key"; we read it from there and never keep it. Older entries have a
"drive_id" (a file on the uploader's Google Drive shared with anyone with the
link, see drive_media.py) or an "audio_key" (our own storage, AUDIO_BACKEND),
and book chapters may have a "url", which takes priority. See docs/data-model.md.

Texts and timings come either from the user ("timing": "manual", status
"ready" at once) or from AI transcription ("timing": "ai"), which only groups
that allow it get, within their quotas (quotas.py):
    1. Created          -> status "pending"  (the queue)
    2. Worker picks it  -> "processing"
    3. Worker finishes  -> "ready" (sentences[lang] and timings filled in, and
                           translated into the entry's "translate_to" languages)
                           or "failed" (error set)

A recording made from a texts file may also have "words": per language a
words audio, a file in a shared source of the group in which single words are
spoken, with where each word is in it:

    "words":     {"nb": {"source_id": ..., "source_key": "media/audio/Ord.m4a",
                         "file_name": "Ord.m4a", "mime_type": "audio/mp4",
                         "size_bytes": 81234,
                         "timings": {"abraham": [1436, 1954], ...}}}

and "word_translations": per pair of languages ("<origin>_<translation>") the
translations of single words, which the app prefers to the origin language's
dictionary:

    "word_translations": {"nb_uk": {"advent": "адвент", "akkurat": "саме, якраз"}}

Sharing: a recording made from the user's own texts ("source": "file") may be
created by any member of the group, as many per month as the group's
"shareRecords" allows (quotas.share_allowance); AI recordings ("source": "ai")
need the uploader or admin role and the AI quotas. A recording whose audio is
still in the queue (or failed) is shown only to its author and group admins:
the others see it once it is ready. It may be deleted by its author, group
admins and system admins.
"""

import json

from fastapi import APIRouter, Depends, Header
from fastapi.responses import FileResponse, RedirectResponse

from ..chat import display_name
from .. import sources
from ..drive_media import check_drive_id, media_duration, stream_response
from ..helpers import LANGUAGES, fail, new_id, utc_now_iso
from ..quotas import ai_allowance, check_ai_quota, check_share_quota, share_allowance
from ..repository import repo
from ..schemas import MAX_WORDS, NewRecordingRequest, RecordingMediaRequest, SentenceEditRequest
from ..security import ADMIN, UPLOADER, current_user, get_membership, require_role
from ..storage import get_storage
from ..transcription import get_duration

router = APIRouter()

MAX_DURATION_SECONDS = 90 * 60
MAX_SENTENCE_LENGTH = 2000
TIMESTAMP_SLACK_MS = 500  # a sentence may end this much past the end of the audio
# Language codes other programs use for one of ours.
LANGUAGE_ALIASES = {"no": "nb", "nob": "nb", "nno": "nn"}


# --- Helpers -----------------------------------------------------------------

def audio_response(entry, name, lang, range_header=None):
    """The response for one language's audio. An entry with a "url" (audio kept
    elsewhere, e.g. imported book chapters) redirects there; this takes priority.
    A "drive_id" is passed through from the user's Google Drive. Otherwise the
    file is served from the configured storage."""
    if entry.get("url"):
        return RedirectResponse(entry["url"], status_code=307)
    if entry.get("source_id"):
        source = repo.get("sources", entry["source_id"])
        if not source:
            fail(404, "The source of this audio no longer exists")
        return sources.stream_file(source, entry["source_key"], range_header, entry.get("mime_type"))
    if entry.get("drive_id"):
        return stream_response(entry["drive_id"], range_header, entry.get("mime_type"))
    if not entry.get("audio_key"):
        fail(404, "Audio missing")
    try:
        path = get_storage().get(entry["audio_key"])
    except FileNotFoundError:
        fail(404, "Audio missing")
    return FileResponse(path, filename=f"{name} ({lang}){path.suffix}")


def delete_stored_audio(entry):
    """Remove the file of an entry kept in our own storage. Files in a source
    (or on the user's Google Drive) belong to Media there and are never deleted."""
    if entry and entry.get("audio_key"):
        get_storage().delete(entry["audio_key"])


def check_language(lang):
    """Fail with 422 unless `lang` is one of the supported language codes."""
    if lang not in LANGUAGES:
        fail(422, "Unsupported language")


def recording_size(recording) -> int:
    """Approximate size in bytes: the media files and words audio (as far as known) plus the texts."""
    media = sum(entry.get("size_bytes") or 0 for entry in recording["audio"].values())
    media += sum(entry.get("size_bytes") or 0 for entry in recording.get("words", {}).values())
    texts = len(json.dumps(recording["sentences"], ensure_ascii=False).encode("utf-8"))
    texts += len(json.dumps(recording.get("word_translations", {}), ensure_ascii=False).encode("utf-8"))
    return media + texts


def is_ready(recording) -> bool:
    """Whether every audio of the recording has its texts and timings (none queued or failed)."""
    return all(entry["status"] == "ready" for entry in recording["audio"].values())


def can_manage(user, membership, recording) -> bool:
    """Its author, group admins and system admins (whose membership says admin)."""
    return recording.get("uploader_id") == user["id"] or membership["role"] == ADMIN


def public_recording(recording) -> dict:
    """Copy of a recording for clients: without the internal storage keys, with
    its author's name and approximate size."""
    audio = {
        lang: {k: v for k, v in entry.items() if k != "audio_key"}
        for lang, entry in recording["audio"].items()
    }
    author_id = recording.get("uploader_id")
    return {**recording, "audio": audio, "author": display_name(author_id) if author_id else "",
            "size_bytes": recording_size(recording)}


def sentence_count(recording) -> int:
    """Number of sentences: the longest sentence list or timing list of any language."""
    lengths = [len(texts) for texts in recording["sentences"].values()]
    lengths += [len(entry["start_ms"]) for entry in recording["audio"].values()]
    return max(lengths, default=0)


def get_recording_for(user, recording_id) -> dict:
    """Load a recording, failing with 404 if missing or 403 if `user` isn't a
    member of its group."""
    recording = repo.get("recordings", recording_id)
    if not recording:
        fail(404, "Recording not found")
    membership = get_membership(user, recording["group_id"])
    # Not ready yet (queued or failed): only for those who may manage it.
    if not is_ready(recording) and not can_manage(user, membership, recording):
        fail(404, "Recording not found")
    return recording


def get_audio_entry(recording, lang) -> dict:
    """The recording's audio in `lang`, failing with 404 if there is none."""
    check_language(lang)
    entry = recording["audio"].get(lang)
    if not entry:
        fail(404, "No audio in this language")
    return entry


def manual_timing(data: RecordingMediaRequest, lang, seconds) -> tuple[list, list, dict]:
    """Check the user's own texts and timings: (start_ms, end_ms, sentences)."""
    starts = data.start_ms or []
    if not starts:
        fail(422, "Give start_ms for every sentence")
    count = len(starts)
    ends = list(data.end_ms or [None] * count)
    if len(ends) != count:
        fail(422, "start_ms and end_ms differ in length")
    audio_end_ms = round(seconds * 1000)
    for i, start in enumerate(starts):
        if start < 0 or (i and start < starts[i - 1]):
            fail(422, f"Sentence {i + 1}: start times must be ascending and not negative")
        if ends[i] is None:
            ends[i] = starts[i + 1] if i + 1 < count and starts[i + 1] > start else audio_end_ms
        if ends[i] <= start or ends[i] > audio_end_ms + TIMESTAMP_SLACK_MS:
            fail(422, f"Sentence {i + 1}: invalid time range (the media is {seconds:.0f} s long)")

    sentences = {}
    for code, texts in (data.sentences or {}).items():
        code = LANGUAGE_ALIASES.get(code, code)
        check_language(code)
        if len(texts) != count:
            fail(422, f"{code}: {len(texts)} sentences, but {count} timings")
        if any(len(t) > MAX_SENTENCE_LENGTH for t in texts):
            fail(422, f"{code}: a sentence is too long")
        sentences[code] = [t.strip() for t in texts]
    if not any(sentences.get(lang, [])):
        fail(422, "The texts in the language of the media are missing")
    return starts, ends, sentences


def media_location(gid, data: RecordingMediaRequest) -> tuple[dict, float]:
    """Check where the media is and measure it: (fields for the audio entry,
    its length in seconds). A file in a shared source must be in one of the
    group's sources; a Google Drive file (older apps) must be shared by link."""
    if data.source_id or data.source_key:
        source = repo.get("sources", data.source_id or "")
        if not source or gid not in source.get("groups", []):
            fail(422, "This source is not one of the group's shared sources")
        key = sources.check_key(data.source_key or "")
        info = sources.file_info(source, key)
        if info is None:
            fail(422, "The media file was not found in the source")
        try:
            # ffprobe doubles as a check that the file really is audio/video.
            seconds = get_duration(sources.presigned_url(source, key))
        except Exception:
            fail(422, "Could not read the media file in the source")
        return {"source_id": source["id"], "source_key": key, "size_bytes": info["size"] or data.size_bytes,
                "mime_type": data.mime_type or info.get("mime_type")}, seconds
    if not data.drive_id:
        fail(422, "Give the media's source_id and source_key")
    check_drive_id(data.drive_id)
    # ffprobe doubles as a check that the file really is audio/video and is shared.
    seconds = media_duration(data.drive_id)
    return {"drive_id": data.drive_id, "size_bytes": data.size_bytes, "mime_type": data.mime_type}, seconds


def words_entries(gid, data: RecordingMediaRequest) -> dict:
    """The checked words audio of a manual request: language -> entry. Each file
    must be in one of the group's shared sources; every timing is
    [start_ms, end_ms] with 0 <= start < end."""
    if not data.words:
        return {}
    if data.mode != "manual":
        fail(422, "Words audio comes only with the user's own texts")
    result = {}
    for code, words in data.words.items():
        lang = LANGUAGE_ALIASES.get(code, code)
        check_language(lang)
        source = repo.get("sources", words.source_id)
        if not source or gid not in source.get("groups", []):
            fail(422, "The words audio is not in one of the group's shared sources")
        key = sources.check_key(words.source_key)
        info = sources.file_info(source, key)
        if info is None:
            fail(422, f"The words audio ({lang}) was not found in the source")
        timings = {}
        for word, span in words.timings.items():
            word = word.strip()
            if (not word or len(word) > 200 or len(span) != 2
                    or not 0 <= span[0] < span[1]):
                fail(422, f"Invalid word timing ({lang}): {word[:50]}")
            timings[word] = [span[0], span[1]]
        if not timings:
            fail(422, f"No word timings ({lang})")
        result[lang] = {"source_id": source["id"], "source_key": key, "file_name": words.file_name,
                        "mime_type": words.mime_type or info.get("mime_type"),
                        "size_bytes": info["size"] or words.size_bytes, "timings": timings}
    return result


def word_translations(data: RecordingMediaRequest) -> dict:
    """The checked word translations of a manual request: "<origin>_<translation>"
    -> word (lower case) -> its translations. Both languages must be supported and
    differ; empty translations are left out."""
    if not data.word_translations:
        return {}
    if data.mode != "manual":
        fail(422, "Word translations come only with the user's own texts")
    result = {}
    total = 0
    for pair, words in data.word_translations.items():
        codes = pair.strip().split("_")
        if len(codes) != 2:
            fail(422, f"Invalid word translation pair: {pair[:20]}")
        origin, target = (LANGUAGE_ALIASES.get(c.strip().lower(), c.strip().lower()) for c in codes)
        check_language(origin)
        check_language(target)
        if origin == target:
            fail(422, f"Invalid word translation pair: {pair[:20]}")
        checked = result.setdefault(f"{origin}_{target}", {})
        for word, translation in words.items():
            word, translation = word.strip().lower(), translation.strip()
            if not word or len(word) > 200 or len(translation) > 1000:
                fail(422, f"Invalid word translation ({pair[:20]}): {word[:50]}")
            if translation:
                checked[word] = translation
        total += len(checked)
        if total > MAX_WORDS * 2:
            fail(422, "Too many word translations")
    return {pair: words for pair, words in result.items() if words}


def receive_media(gid, recording_id, lang, user, membership, data: RecordingMediaRequest, save,
                  share=False, translate_to=()) -> dict:
    """Shared steps: check the media file and the texts or the AI quota, and call
    `save(entry, sentences, words, translations)` with the new audio entry, the
    sentences to set (language -> texts; empty for AI), the words audio to set
    (language -> entry, see words_entries) and the word translations to set
    (pair -> words, see word_translations). Returns the entry.

    The lock is held from the quota check until `save` has run, so two
    simultaneous requests can't both squeeze under the same limit. `share`: a
    new recording from the user's own texts, which counts against the group's
    share limit. `translate_to`: (AI) languages to translate the sentences into.
    """
    check_language(lang)
    location, seconds = media_location(gid, data)
    if seconds <= 0 or seconds > MAX_DURATION_SECONDS:
        fail(422, "Invalid duration (maximum 90 minutes)")
    manual = data.mode == "manual"
    starts, ends, sentences = manual_timing(data, lang, seconds) if manual else ([], [], {})
    words = words_entries(gid, data)
    translations = word_translations(data)

    with repo.lock:
        if manual and share:
            check_share_quota(gid, user)
        if not manual:
            check_ai_quota(gid, user, membership, seconds)
        entry = {
            **location,
            "media_kind": data.media_kind,
            "file_name": data.file_name,
            "timing": data.mode,
            "status": "ready" if manual else "pending",
            "error": None,
            "duration_seconds": seconds,
            "uploader_id": user["id"],
            "created_at": utc_now_iso(),
            "start_ms": starts,
            "end_ms": ends,
        }
        if not manual and translate_to:
            entry["translate_to"] = list(translate_to)
        save(entry, sentences, words, translations)
    return entry


# --- Endpoints ----------------------------------------------------------------

@router.get("/api/groups/{gid}/ai-allowance")
def get_ai_allowance(gid: str, user=Depends(current_user)):
    """Whether the user may have a recording transcribed by AI in this group now,
    and how much is left this month (see quotas.ai_allowance)."""
    membership = require_role(user, gid, [UPLOADER, ADMIN])
    return ai_allowance(gid, user, membership)


@router.get("/api/groups/{gid}/share-allowance")
def get_share_allowance(gid: str, user=Depends(current_user)):
    """How many recordings with their own texts the user may still share in
    this group this month (see quotas.share_allowance)."""
    get_membership(user, gid)
    return share_allowance(gid, user)


@router.post("/api/groups/{gid}/recordings", status_code=202)
def create_recording(gid: str, data: NewRecordingRequest, user=Depends(current_user)):
    """Create a recording from a media file in a shared source of the group, spoken
    in `language`. With mode "manual" (the user's own texts) any member may
    share it, within the group's share limit. With mode "ai" (uploaders and
    admins) it is queued for transcription and translation into `translations`,
    and shown to the rest of the group once ready."""
    manual = data.mode == "manual"
    membership = get_membership(user, gid) if manual else require_role(user, gid, [UPLOADER, ADMIN])
    if not data.name.strip():
        fail(422, "Invalid name")
    check_language(data.language)
    translate_to = []
    for code in data.translations:
        code = LANGUAGE_ALIASES.get(code, code)
        check_language(code)
        if code != data.language and code not in translate_to:
            translate_to.append(code)
    recording_id = new_id()

    def save(entry, sentences, words, translations):
        repo.put("recordings", recording_id, {
            "id": recording_id,
            "group_id": gid,
            "name": data.name.strip(),
            "uploader_id": user["id"],
            "created_at": utc_now_iso(),
            "source": "file" if manual else "ai",
            "audio": {data.language: entry},
            "sentences": sentences,
            **({"words": words} if words else {}),
            **({"word_translations": translations} if translations else {}),
        })

    entry = receive_media(gid, recording_id, data.language, user, membership, data, save,
                          share=manual, translate_to=translate_to)
    return {"id": recording_id, "language": data.language, "status": entry["status"]}


@router.put("/api/recordings/{rid}/audio/{lang}", status_code=202)
def set_audio(rid: str, lang: str, data: RecordingMediaRequest, user=Depends(current_user)):
    """Add the audio in another language to a recording, or replace the audio of
    a language. With mode "manual" the given languages' sentences are replaced."""
    recording = get_recording_for(user, rid)
    gid = recording["group_id"]
    membership = require_role(user, gid, [UPLOADER, ADMIN])
    replaced = {}

    def save(entry, sentences, words, translations):
        current = repo.get("recordings", rid)  # fresh copy: we are under the lock now
        if not current:
            fail(404, "Recording not found")
        replaced["entry"] = current["audio"].get(lang)
        current["audio"][lang] = entry
        current["sentences"].update(sentences)
        if words:
            current.setdefault("words", {}).update(words)
        if translations:
            current.setdefault("word_translations", {}).update(translations)
        repo.put("recordings", rid, current)

    entry = receive_media(gid, rid, lang, user, membership, data, save)
    delete_stored_audio(replaced.get("entry"))
    return {"id": rid, "language": lang, "status": entry["status"]}


@router.get("/api/groups/{gid}/recordings")
def list_recordings(gid: str, user=Depends(current_user)):
    """The group's recordings (any member may list): the ready ones, and those
    still queued or failed that the user may manage (their own; all of them
    for group admins)."""
    membership = get_membership(user, gid)
    return [public_recording(r) for r in repo.list("recordings")
            if r["group_id"] == gid and (is_ready(r) or can_manage(user, membership, r))]


@router.get("/api/recordings/{rid}")
def get_recording(rid: str, user=Depends(current_user)):
    """One recording, including its sentences in every language."""
    return public_recording(get_recording_for(user, rid))


@router.get("/api/recordings/{rid}/audio/{lang}")
def get_audio(rid: str, lang: str, user=Depends(current_user),
              range_header: str | None = Header(None, alias="Range")):
    """Download/stream the recording's audio (or video) file in `lang`."""
    recording = get_recording_for(user, rid)
    return audio_response(get_audio_entry(recording, lang), recording["name"], lang, range_header)


@router.get("/api/recordings/{rid}/words/{lang}")
def get_words_audio(rid: str, lang: str, user=Depends(current_user),
                    range_header: str | None = Header(None, alias="Range")):
    """Download/stream the recording's words audio in `lang` (from its shared source)."""
    recording = get_recording_for(user, rid)
    entry = recording.get("words", {}).get(lang)
    if not entry:
        fail(404, "This recording has no words audio in that language")
    source = repo.get("sources", entry["source_id"])
    if not source:
        fail(404, "The source of this words audio no longer exists")
    return sources.stream_file(source, entry["source_key"], range_header, entry.get("mime_type"))


@router.patch("/api/recordings/{rid}/sentences/{lang}/{index}")
def edit_sentence(rid: str, lang: str, index: int, data: SentenceEditRequest, user=Depends(current_user)):
    """Correct one sentence in `lang`: its text and/or its timing in that
    language's audio.

    Text can be set for any language, which is how translations are added;
    the language's list is padded with empty strings up to `index`.
    """
    recording = get_recording_for(user, rid)
    require_role(user, recording["group_id"], [UPLOADER, ADMIN])
    check_language(lang)

    has_timing = data.start_ms is not None or data.end_ms is not None
    if data.text is None and not has_timing:
        fail(422, "Nothing to change")
    if index < 0 or index >= sentence_count(recording):
        fail(404, "Sentence not found")

    entry = recording["audio"].get(lang)
    if has_timing:
        if data.start_ms is None or data.end_ms is None:
            fail(422, "Give both start_ms and end_ms")
        if not entry or index >= len(entry["start_ms"]):
            fail(404, "No timing for this sentence in this language")
        max_end_ms = entry["duration_seconds"] * 1000 + TIMESTAMP_SLACK_MS
        if data.end_ms <= data.start_ms or data.end_ms > max_end_ms:
            fail(422, "Invalid timestamp range")
        entry["start_ms"][index] = data.start_ms
        entry["end_ms"][index] = data.end_ms

    if data.text is not None:
        texts = recording["sentences"].setdefault(lang, [])
        texts.extend([""] * (index + 1 - len(texts)))
        texts[index] = data.text

    repo.put("recordings", rid, recording)
    texts = recording["sentences"].get(lang, [])
    has_entry_timing = bool(entry) and index < len(entry["start_ms"])
    return {
        "index": index,
        "language": lang,
        "text": texts[index] if index < len(texts) else "",
        "start_ms": entry["start_ms"][index] if has_entry_timing else None,
        "end_ms": entry["end_ms"][index] if has_entry_timing else None,
    }


@router.delete("/api/recordings/{rid}")
def delete_recording(rid: str, user=Depends(current_user)):
    """Delete the recording, and its audio files kept in our storage (media in
    a source or on Google Drive stays there). Its author, group admins and system admins."""
    recording = get_recording_for(user, rid)
    if not can_manage(user, get_membership(user, recording["group_id"]), recording):
        fail()
    for entry in recording["audio"].values():
        delete_stored_audio(entry)
    repo.delete("recordings", rid)
    return {"deleted": True}


@router.post("/api/recordings/{rid}/transcribe/{lang}", status_code=202)
def queue_transcription(rid: str, lang: str, user=Depends(current_user)):
    """Put a pending or failed audio (back) in the transcription queue."""
    recording = get_recording_for(user, rid)
    require_role(user, recording["group_id"], [UPLOADER, ADMIN])
    entry = get_audio_entry(recording, lang)
    if entry["status"] not in ("pending", "failed"):
        fail(409, "Job already processed or running")

    entry["status"] = "pending"
    entry["error"] = None
    repo.put("recordings", rid, recording)
    return {"status": "pending", "id": rid, "language": lang}
