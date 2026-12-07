"""
Request bodies (what clients send in JSON).

FastAPI validates incoming JSON against these models automatically and replies
with 422 and a description of the problem if it doesn't match.
"""

from typing import Literal

from pydantic import BaseModel, Field


class LoginRequest(BaseModel):
    email: str
    password: str


class CreateUserRequest(BaseModel):
    email: str
    password: str = Field(min_length=10)


class SignupFields(BaseModel):
    """The sign-up form's fields (body of POST /api/checksum)."""

    email: str = Field(min_length=3, max_length=254)
    password: str = Field(min_length=10, max_length=200)
    info: str = Field(default="", max_length=2000)  # who they are / why they want access


class SignupRequest(SignupFields):
    """A request for an account; a system admin approves or rejects it.
    `checksum` is what POST /api/checksum returned for the same fields."""

    checksum: str = Field(max_length=128)
    captchaToken: str = Field(max_length=1000)    # from POST /api/captcha
    captchaSolution: int = Field(ge=0, le=2**53)  # the proof-of-work answer
    website: str = Field(default="", max_length=200)  # honeypot: must stay empty


class ApproveCandidateRequest(BaseModel):
    """Optionally put the approved user straight into a group."""

    groupId: str | None = None
    role: str = "viewer"  # "viewer", "uploader" or "admin"


class GroupChatSettings(BaseModel):
    """A group's chat settings (see chat.GROUP_CHAT_DEFAULTS). In a PATCH, fields
    left out (null) keep their current value."""

    anonymous: bool | None = None
    family: bool | None = None
    subgroupLimitPerYear: int | None = Field(default=None, ge=0, le=10000)
    chatPerDayKb: int | None = Field(default=None, ge=1, le=100000)
    expirationDays: int | None = Field(default=None, ge=1, le=3650)


class CreateGroupRequest(GroupChatSettings):
    """A new group; chat settings left out get their defaults."""

    name: str = Field(min_length=1, max_length=100)
    privilege: int = 7
    # Recordings with their own texts each member may share per month (0 = none).
    # Left out: 0 for privilege 0 ("Basic"), else 100 (see quotas.share_limit).
    shareRecords: int | None = Field(default=None, ge=0, le=100000)


# --- Chat ---

class ChatProfileRequest(BaseModel):
    """The name shown in Chat and, optionally, a new small photo (base64 PNG or
    JPEG, at most 64 kB). Without `photo` the current photo is kept."""

    displayName: str = Field(min_length=1, max_length=60)
    photo: str | None = Field(default=None, max_length=90000)


class ChatAttachment(BaseModel):
    """A file in a shared source of the chat's group (`sourceId` and `key`), read
    by the members through GET /api/sources/{sourceId}/file. Messages sent by
    older versions have a Google Drive `url` (and `driveId`) instead."""

    kind: Literal["picture", "audio", "video", "file"]
    name: str = Field(min_length=1, max_length=200)
    sourceId: str = Field(default="", max_length=64)
    key: str = Field(default="", max_length=1024)
    url: str = Field(default="", max_length=500)  # older messages: https://drive.google.com/...
    driveId: str = Field(default="", max_length=200, pattern=r"^[A-Za-z0-9_-]*$")
    mimeType: str = Field(default="", max_length=100)
    size: int | None = Field(default=None, ge=0)


class ChatMessageRequest(BaseModel):
    text: str = Field(default="", max_length=4000)
    attachments: list[ChatAttachment] = Field(default_factory=list, max_length=10)


class CreateSubgroupRequest(BaseModel):
    groupId: str
    name: str = Field(min_length=1, max_length=100)
    family: bool = False


class InviteRequest(BaseModel):
    userIds: list[str] = Field(min_length=1, max_length=50)


class DirectChatRequest(BaseModel):
    groupId: str
    userId: str


class LocationRequest(BaseModel):
    lat: float = Field(ge=-90, le=90)
    lng: float = Field(ge=-180, le=180)
    accuracy: float | None = Field(default=None, ge=0)


class MemberRequest(BaseModel):
    """Add a user to a group, or change their role/quota/enabled state."""

    role: str = "viewer"  # "viewer", "uploader" or "admin" (checked in the endpoint)
    enabled: bool = True
    # Optional limits, each a non-negative int or null (= unlimited):
    #   max_recordings_per_month, max_audio_minutes_per_month,
    #   max_recording_duration_minutes
    quota: dict = {}


class AIConfigRequest(BaseModel):
    """Per-group transcription settings."""

    enabled: bool = True  # false: members may not have recordings transcribed by AI
    provider: str = "openai"
    model: str = "whisper-1"
    # Total audio minutes the whole group may upload per month; null = unlimited.
    monthly_audio_minutes_limit: int | None = None


MAX_SENTENCES = 10000
MAX_WORDS = 50000  # per language's words audio


class WordsAudioRequest(BaseModel):
    """One language's words audio (mode "manual" only): an audio file saved through
    Media in a shared source of the group, in which single words are spoken, and
    `timings`: word -> [start_ms, end_ms] in that file (the texts file's "words")."""

    source_id: str = Field(max_length=64)
    source_key: str = Field(max_length=1024)
    file_name: str | None = Field(default=None, max_length=300)
    mime_type: str | None = Field(default=None, max_length=100)
    size_bytes: int | None = Field(default=None, ge=0)
    timings: dict[str, list[int]] = Field(max_length=MAX_WORDS)


class RecordingMediaRequest(BaseModel):
    """One language's audio: a file saved through Media in a shared source of
    the group (`source_id` and `source_key`; older versions sent a Google Drive
    `drive_id` instead), and where its texts and timings come from.

    mode "ai":     transcribed by the server (if the group allows and quotas permit).
    mode "manual": `start_ms` (and optionally `end_ms`) for every sentence of the
                   audio, and `sentences` (language code -> texts, same length);
                   the audio's own language must be among them. A missing end
                   is the next sentence's start, or the end of the audio.
    """

    source_id: str | None = Field(default=None, max_length=64)
    source_key: str | None = Field(default=None, max_length=1024)
    drive_id: str | None = Field(default=None, max_length=200)
    media_kind: Literal["audio", "video"] = "audio"
    mime_type: str | None = Field(default=None, max_length=100)
    file_name: str | None = Field(default=None, max_length=300)
    size_bytes: int | None = Field(default=None, ge=0)  # of the media file, for the app's lists
    mode: Literal["ai", "manual"]
    sentences: dict[str, list[str]] | None = None
    start_ms: list[int] | None = Field(default=None, max_length=MAX_SENTENCES)
    end_ms: list[int | None] | None = Field(default=None, max_length=MAX_SENTENCES)
    # Mode "manual": language -> its words audio (see WordsAudioRequest).
    words: dict[str, WordsAudioRequest] | None = Field(default=None, max_length=30)
    # Mode "manual": "<origin>_<translation>" (language codes) -> word in the origin
    # language -> its comma-separated translations (the texts file's "word_translations").
    # The app prefers them to the origin language's dictionary.
    word_translations: dict[str, dict[str, str]] | None = Field(default=None, max_length=500)


class NewRecordingRequest(RecordingMediaRequest):
    name: str = Field(min_length=1, max_length=200)
    language: str  # the language spoken in the media
    # Mode "ai": languages to translate the transcribed sentences into.
    translations: list[str] = Field(default_factory=list, max_length=30)


class SentenceEditRequest(BaseModel):
    """Correct one sentence in one language: its text, its timing in that
    language's audio, or both. Timing needs both start_ms and end_ms."""

    text: str | None = Field(default=None, min_length=1)
    start_ms: int | None = Field(default=None, ge=0)
    end_ms: int | None = Field(default=None, gt=0)


# --- Plan, shop and email verification (routes/plans.py) ---

class CandidateRef(BaseModel):
    """Who a /app/plan/ or /app/shop/ call is for: a candidate (`candidateId`, with the plan token
    POST /api/signup returned) or a Basic user upgrading to Pro (`userId`, with the token
    of the link from POST /api/me/upgrade-link). The token proves the caller is that person."""

    candidateId: str = Field(default="", max_length=64)
    userId: str = Field(default="", max_length=64)
    token: str = Field(max_length=128)


class ChoosePlanRequest(CandidateRef):
    plan: Literal["basic", "pro"]


class StartPaymentRequest(CandidateRef):
    currency: Literal["EUR", "USD", "NOK"]


class VerifyEmailRequest(BaseModel):
    token: str = Field(min_length=10, max_length=200)


# --- Notifications (routes/notifications.py) ---

class CreateNotificationRequest(BaseModel):
    """A message shown in the app. Optional fields left out (or empty) mean "no limit";
    see routes/notifications.py for who receives it."""

    text: str = Field(min_length=1, max_length=5000)
    # <=10 info, 11-20 warning, 21-30 critical, >=31 fatal; last digit: 0 always, 1 once, else until dismissed
    severity: int = Field(ge=0, le=1000)
    versionFrom: str | None = Field(default=None, max_length=50)
    versionTo: str | None = Field(default=None, max_length=50)
    groupId: str | None = Field(default=None, max_length=64)
    userId: str | None = Field(default=None, max_length=254)  # user id or email
    privilegeFrom: int | None = None
    privilegeTo: int | None = None
    datetimeFrom: str | None = Field(default=None, max_length=40)  # ISO-8601; without zone = UTC
    datetimeTo: str | None = Field(default=None, max_length=40)


# --- Shared sources (routes/sources.py) ---

class SourceRequest(BaseModel):
    """An S3-compatible bucket for groups. On a change, an empty
    `secret_access_key` keeps the one saved before."""

    name: str = Field(min_length=1, max_length=100)
    endpoint_url: str = Field(min_length=8, max_length=500, pattern=r"^https?://\S+$")
    access_key_id: str = Field(min_length=1, max_length=200)
    secret_access_key: str = Field(default="", max_length=500)
    bucket: str = Field(min_length=1, max_length=255)
    region: str = Field(default="auto", max_length=64)
    addressing_style: Literal["path", "virtual"] = "path"
    groups: list[str] = Field(default_factory=list, max_length=500)


class SourceTestRequest(SourceRequest):
    """Settings to try; with `id`, a missing secret is taken from that source."""

    id: str | None = Field(default=None, max_length=64)
