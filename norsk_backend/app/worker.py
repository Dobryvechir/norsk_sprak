"""
Background transcription worker.

Run it as a separate process next to the API server (exactly one worker):

    python -m app.worker

It loops forever: pick the next audio with status "pending" (any recording,
any language), transcribe it in its language, translate the sentences into the
entry's "translate_to" languages, save the sentences and timings, and record
the usage. The audio's status goes:

    pending -> processing -> ready     (success)
                          -> failed    (error message saved in "error")

A failed audio can be queued again with POST /api/recordings/{id}/transcribe/{lang}.
"""

import time

from . import sources
from .drive_media import download_to_temp
from .helpers import utc_now_iso
from .migrations import upgrade_recordings
from .repository import repo
from .storage import get_storage
from .transcription import transcribe
from .translation import translate_sentences

IDLE_SLEEP_SECONDS = 3  # how long to wait when there's nothing to do


def recover_interrupted_jobs() -> int:
    """Put audio left in "processing" back to "pending".

    Only one worker runs, so at startup nothing can really be processing: any
    such audio was interrupted by a crash or restart, and would otherwise
    stay stuck forever. Returns how many were reset.
    """
    count = 0
    for recording in repo.list("recordings"):
        stuck = [entry for entry in recording["audio"].values() if entry["status"] == "processing"]
        for entry in stuck:
            entry["status"] = "pending"
        if stuck:
            repo.put("recordings", recording["id"], recording)
            count += len(stuck)
    return count


def audio_identity(entry) -> tuple:
    """What tells one audio from its replacement: a replaced audio has a new
    audio_key, source file, drive_id or created_at."""
    return (entry.get("audio_key"), entry.get("source_id"), entry.get("source_key"), entry.get("drive_id"),
            entry.get("created_at"))


def save_result(recording_id, lang, identity, changes, sentences=None, translations=None) -> bool:
    """Apply the worker's results to the current copy of the recording.

    Transcription takes long, and meanwhile the recording may have been
    deleted, the audio replaced (see audio_identity), or other languages edited.
    So only this language's audio entry (and sentences, plus the sentences of
    `translations`: language -> texts) are changed, and only if it is still the
    same audio. Returns False if it is gone.
    """
    with repo.lock:
        recording = repo.get("recordings", recording_id)
        entry = recording and recording["audio"].get(lang)
        if not entry or audio_identity(entry) != identity:
            return False
        entry.update(changes)
        if sentences is not None:
            recording["sentences"][lang] = sentences
        recording["sentences"].update(translations or {})
        repo.put("recordings", recording_id, recording)
        return True


def next_pending():
    """(recording, language) of the next audio to transcribe, or (None, None)."""
    for recording in repo.list("recordings"):
        for lang, entry in recording["audio"].items():
            if entry["status"] == "pending":
                return recording, lang
    return None, None


def run_once() -> bool:
    """Process at most one pending audio.

    Returns True if something was picked up (successfully or not),
    False if there was nothing pending.
    """
    recording, lang = next_pending()
    if recording is None:
        return False
    entry = recording["audio"][lang]
    identity = audio_identity(entry)

    # Mark it straight away so the app shows it is being worked on.
    if not save_result(recording["id"], lang, identity, {"status": "processing"}):
        return True  # deleted or replaced since we listed it

    temp_path = None
    try:
        ai = repo.get("groups", recording["group_id"])["ai"]
        if entry.get("source_id"):
            # In a shared source: a temporary copy, deleted below.
            source = repo.get("sources", entry["source_id"])
            if not source:
                raise RuntimeError("The source of this audio no longer exists")
            temp_path = audio_path = sources.download_to_temp(source, entry["source_key"])
        elif entry.get("drive_id"):
            # On the uploader's Google Drive: a temporary copy, deleted below.
            temp_path = audio_path = download_to_temp(entry["drive_id"])
        else:
            audio_path = get_storage().get(entry["audio_key"])
        size_bytes = audio_path.stat().st_size
        sentences = transcribe(audio_path, ai["provider"], ai["model"], language=lang)
        texts = [s["text"] for s in sentences]
        translations = {
            target: translate_sentences(texts, lang, target)
            for target in entry.get("translate_to") or [] if target != lang
        }

        save_result(recording["id"], lang, identity, {
            "status": "ready",
            "error": None,
            "size_bytes": entry.get("size_bytes") or size_bytes,
            "start_ms": [s["start_ms"] for s in sentences],
            "end_ms": [s["end_ms"] for s in sentences],
        }, sentences=texts, translations=translations)

        # One usage record per transcribed audio. Written even if the
        # recording is deleted meanwhile: the AI minutes were spent either way.
        usage_id = f"{recording['id']}_{lang}"
        repo.put("usage", usage_id, {
            "id": usage_id,
            "recording_id": recording["id"],
            "language": lang,
            "group_id": recording["group_id"],
            "user_id": entry["uploader_id"],
            "audio_minutes": entry["duration_seconds"] / 60,
            "provider": ai["provider"],
            "model": ai["model"],
            "translated_to": sorted(translations),
            "created_at": utc_now_iso(),
        })
    except Exception as e:
        # Keep stored error messages short.
        save_result(recording["id"], lang, identity, {"status": "failed", "error": str(e)[:500]})
    finally:
        if temp_path:
            temp_path.unlink(missing_ok=True)

    return True


if __name__ == "__main__":
    upgraded = upgrade_recordings()
    if upgraded:
        print(f"Converted {upgraded} recording(s) to the multi-language format")
    recovered = recover_interrupted_jobs()
    if recovered:
        print(f"Re-queued {recovered} audio file(s) interrupted by a previous shutdown")
    while True:
        if not run_once():
            time.sleep(IDLE_SLEEP_SECONDS)
