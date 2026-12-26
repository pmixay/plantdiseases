"""The server side of one live pass.

``/live/confirm`` runs Gamma on the photos of the pass's leaves, up to three of
each from different sides, and Frontier on the few it was least sure of; ``/live/identify`` names the plant from the pass's wide
frame. Both are metered as one ``live_scan`` unit, keyed on the pass id. The
work itself is a job in ``live_jobs``; the requests only start it or watch it.
"""

from __future__ import annotations

import asyncio
import io
import json
import re
from collections.abc import AsyncGenerator, Awaitable, Callable
from contextlib import aclosing
from functools import partial
from itertools import islice
from pathlib import Path
from typing import Any

from fastapi import APIRouter, Depends, File, HTTPException, Request
from fastapi import UploadFile as FormFile
from fastapi.responses import JSONResponse, StreamingResponse
from PIL import Image
from python_multipart.exceptions import MultipartParseError
from python_multipart.multipart import parse_options_header
from starlette.datastructures import Headers, UploadFile
from starlette.formparsers import MultiPartException, MultiPartParser
from starlette.requests import ClientDisconnect

try:
    from . import analysis, analysis_payload
    from . import pipeline as pipeline_module
    from .live_jobs import Conflict, Job, State, digest
except ImportError:
    import analysis
    import analysis_payload
    import pipeline as pipeline_module
    from live_jobs import Conflict, Job, State, digest


MAX_LEAVES = 8
# Photos of one leaf from different sides.
MAX_VIEWS = 3
MAX_FRAMES = MAX_LEAVES * MAX_VIEWS
MAX_FRAME_BYTES = 1024 * 1024
MAX_DIMENSION = 1024
# Leaves per pass that may get a second opinion from the larger model.
MAX_FRONTIER_FRAMES = 2
# The part of a pass's time for second and third photos. The rest is for Frontier.
_VIEWS_SHARE = 0.6
_VIEWS = re.compile(r"[1-9](?:,[1-9])*", re.ASCII)
# A Gamma answer with any of these is not one the phone can confirm: the
# calibrated top-1 is under the pipeline's own confidence floors.
_UNCERTAIN_WARNINGS = frozenset({"low_confidence", "very_low_confidence", "uncertain_healthy"})
_NO_STORE = {"Cache-Control": "no-store"}

NDJSON = "application/x-ndjson"
# A line at least this often keeps a phone and a proxy from giving up on a quiet stream.
HEARTBEAT_SECONDS = 8.0
_STREAM_HEADERS = {
    **_NO_STORE,
    # nginx and GZipMiddleware would otherwise hold lines back to fill a buffer.
    "X-Accel-Buffering": "no",
    "Content-Encoding": "identity",
}
# Uploads of one pass's retries at a time. They wait for a job that already
# holds its slot, so a full server does not turn them away.
MAX_RETRY_UPLOADS = 2

# Parse the form inside the handler so authentication, availability and
# admission control all run before multipart spooling, even for empty POSTs.
_REQUEST_BODY = {
    "required": True,
    "content": {
        "multipart/form-data": {
            "schema": {
                "type": "object",
                "additionalProperties": False,
                "required": ["frames"],
                "properties": {
                    "frames": {
                        "description": (
                            "JPEG frames, each at most 1 MiB and 1024 px on its longest side. "
                            f"One per leaf and at most {MAX_LEAVES}, or grouped by leaf as `views` says."
                        ),
                        "type": "array",
                        "minItems": 1,
                        "maxItems": MAX_FRAMES,
                        "items": {"type": "string", "format": "binary"},
                    },
                },
            },
        },
    },
}


def _ready(m, manifest: Callable[[Path], dict]) -> bool:
    if m.pipeline is None or m.ACCOUNT_BETA_SYNTHETIC_PIPELINE:
        return False
    if getattr(m.pipeline.classifier, "model_family", None) != "gamma":
        return False
    try:
        return manifest(m.LIVE_STATIC_DIR).get("available") is True
    except (OSError, ValueError):
        # A bundle becoming unreadable between the stat and hash is unavailable.
        return False


def _decode_frames(m, frames: list[bytes]) -> list[Image.Image]:
    return [_decode(m, data) for data in frames]


def _by_leaf(photos: list[Image.Image], counts: list[int] | None) -> list[list[Image.Image]]:
    rest = iter(photos)
    return [list(islice(rest, count)) for count in counts or [1] * len(photos)]


def _decode(m, data: bytes) -> Image.Image:
    m._validate_image_bytes(data)
    try:
        # Reject huge dimensions before Pillow allocates a decoded bitmap.
        with Image.open(io.BytesIO(data), formats=["JPEG"]) as jpeg:
            if min(jpeg.size) < m.MIN_IMAGE_DIMENSION:
                raise HTTPException(400, "live_frame_too_small")
            if max(jpeg.size) > MAX_DIMENSION:
                raise HTTPException(400, "live_frame_too_large")
    except (OSError, ValueError, Image.DecompressionBombError) as exc:
        raise HTTPException(400, "invalid_live_jpeg") from exc
    return m._open_image(data)


class _FrameParser(MultiPartParser):
    """Reject an incomplete final part before Starlette returns a partial form."""

    def __init__(self, request: Request, limit: int):
        self.complete = False
        super().__init__(request.headers, self._stream(request), max_files=limit, max_fields=0)

    def on_end(self) -> None:
        self.complete = True

    async def _stream(self, request: Request) -> AsyncGenerator[bytes, None]:
        async with aclosing(request.stream()) as stream:
            async for chunk in stream:
                yield chunk
        # python-multipart.finalize() accepts EOF without a closing boundary.
        # Raise inside parse() so Starlette closes even unfinished uploads.
        if not self.complete:
            raise MultiPartException("Missing final multipart boundary")


def _leaf_views(views: str | None) -> list[int] | None:
    """How many photos each leaf has, or ``None`` when every photo is its own leaf."""
    if views is None:
        return None
    if len(views) > 2 * MAX_LEAVES or not _VIEWS.fullmatch(views):
        raise HTTPException(400, "invalid_live_views")
    counts = [int(count) for count in views.split(",")]
    if len(counts) > MAX_LEAVES or max(counts) > MAX_VIEWS:
        raise HTTPException(400, "invalid_live_views")
    return counts


async def _read_frames(request: Request, counts: list[int] | None = None) -> list[bytes]:
    frames = []
    limit = MAX_LEAVES if counts is None else sum(counts)
    media_type, _ = parse_options_header(request.headers.get("content-type"))
    if media_type != b"multipart/form-data":
        raise HTTPException(400, "invalid_live_form")
    parser = _FrameParser(request, limit)
    try:
        async with aclosing(parser.stream):
            form = await parser.parse()
    except (MultiPartException, MultipartParseError, ClientDisconnect) as exc:
        raise HTTPException(400, "invalid_live_form") from exc
    try:
        parts = form.multi_items()
        if not 1 <= len(parts) <= limit or (counts is not None and len(parts) != limit):
            raise HTTPException(400, "invalid_live_frame_count")
        for key, part in parts:
            if key != "frames" or not isinstance(part, UploadFile) or part.content_type != "image/jpeg":
                raise HTTPException(400, "expected_live_jpeg")
            data = await part.read(MAX_FRAME_BYTES + 1)
            if len(data) > MAX_FRAME_BYTES:
                raise HTTPException(400, "live_frame_too_large")
            frames.append(data)
    finally:
        await form.close()
    return frames


def hardness(result: dict) -> tuple[int, float] | None:
    """How unsure Gamma was about one leaf, or ``None`` when it was sure.

    The hardest leaf is one whose photos disagree: a disease that shows on one
    side only is what several photos are for. Otherwise a leaf is hard when
    Gamma looked at a plant and could not settle: its conformal set holds more
    than one class, its calibrated top-1 fell under
    the pipeline's confidence floors (the ``low_confidence`` family of
    warnings), or it abstained without a rejection reason. A blurred frame, a
    ``not_a_plant`` answer and the out-of-distribution gate are rejections,
    not doubt: a second model cannot fix the photo, so they are never hard.
    Larger sets rank first, then lower confidence.
    """
    reason = result.get("abstention_reason")
    if result.get("abstained"):
        return (1, 0.0) if reason == "unknown" else None
    classes = (result.get("prediction_set") or {}).get("classes") or []
    warnings = {str(item) for item in result.get("warnings") or []}
    if pipeline_module.VIEWS_DISAGREE in warnings:
        return len(result.get("all_probs") or {}) + 1, -float(result.get("confidence") or 0.0)
    if len(classes) <= 1 and not warnings & _UNCERTAIN_WARNINGS:
        return None
    return max(len(classes), 1), -float(result.get("confidence") or 0.0)


def hardest(results: list[dict], limit: int = MAX_FRONTIER_FRAMES) -> list[int]:
    """Indices of the hardest leaves, hardest first, at most ``limit``."""
    ranked = [(score, index) for index, r in enumerate(results) if (score := hardness(r))]
    ranked.sort(key=lambda item: (-item[0][0], -item[0][1], item[1]))
    return [index for _, index in ranked[:limit]]


def _payload(raw: dict, family: str) -> dict:
    payload = analysis_payload.build_analyze_payload(
        raw, scan_id=None, species_payload=None, species_override=None,
        served_family=family, requested_family=family, family_fallback_reason=None,
    )
    # Confirmation is leaf-only: the plant is named by ``/live/identify``
    # from the wide frame and must never be implied by a leaf frame.
    payload.pop("species", None)
    if views := raw.get("views"):
        payload["views"] = views
    return payload


def _deciding(raws: list[dict], leaf: dict) -> int:
    """The photo a second opinion is about: the clearest sign of a disease the verdict
    does not name, or else the photo the verdict rests on."""
    if pipeline_module.VIEWS_DISAGREE in leaf["warnings"]:
        others = [
            index for index, raw in enumerate(raws)
            if pipeline_module._clearly_diseased(raw) and raw["class_name"] != leaf["class_name"]
        ]
        return max(others, key=lambda index: float(raws[index]["confidence"]))
    return leaf["views"]["lead"]


class _Budget:
    """Whether there is time for one more photo of a leaf that already has an answer."""

    def __init__(self, timeout: float):
        self._clock = asyncio.get_running_loop().time
        self._start = self._clock()
        self._limit = self._start + timeout * _VIEWS_SHARE
        self._judged = 0

    def judged(self) -> None:
        self._judged += 1

    def allows(self, leaves_left: int) -> bool:
        """Every leaf still waiting for its first photo comes first."""
        now = self._clock()
        each = (now - self._start) / max(self._judged, 1)
        return now + each * (leaves_left + 1) <= self._limit


async def _confirm(m, leaves: list[list[Image.Image]], job: Job, timeout: float) -> None:
    """Gamma on every leaf the job has no answer for, then the second opinions."""
    # Use the serving pipeline's actual detector, classifier, uncertainty
    # gates and wire payload. No cache, interaction tokens, vendor lookup,
    # scan recording, or training capture belongs to a live scan.
    deadline = asyncio.get_running_loop().time() + timeout
    budget = _Budget(timeout)
    deciding: dict[int, int] = {}
    try:
        async with asyncio.timeout_at(deadline):
            for index, photos in enumerate(leaves):
                if job.results[index] is not None:
                    continue
                left = sum(result is None for result in job.results) - 1
                raws: list[dict] = []
                for photo in photos:
                    if raws and not budget.allows(left):
                        break
                    raws.append(await job.infer(m._get_inference_executor(), m.pipeline.analyze, photo))
                    budget.judged()
                raw = raws[0]
                if len(raws) > 1:
                    raw = m.pipeline.combine_views(raws)
                    deciding[index] = _deciding(raws, raw)
                job.publish(index, _payload(raw, "gamma"))
    except TimeoutError as exc:
        raise HTTPException(504, "live_analysis_timeout") from exc
    # A run after a failed one keeps the answers there were, each with the photo it rests on.
    for index, result in enumerate(job.results):
        deciding.setdefault(index, ((result or {}).get("views") or {}).get("lead", 0))
    chosen = [photos[deciding[index]] for index, photos in enumerate(leaves)]
    job.report = await _escalate(m, chosen, job, deadline, deciding)


async def _escalate(
    m, frames: list[Image.Image], job: Job, deadline: float, deciding: dict[int, int] | None = None,
) -> dict:
    """Re-run the hardest leaves on Frontier; its answer replaces Gamma's.

    ``frames`` holds one photo per leaf, and ``deciding`` which of its photos
    that is. Never fails the pass: with no Frontier pipeline, when it errors, or
    when the pass runs out of time, the Gamma answers stand and the status says why.
    """
    results = [result for result in job.results if result is not None]
    chosen = hardest(results)
    report: dict = {"status": "not_needed", "requested": len(chosen), "frames": []}
    if not chosen:
        return report
    pipeline = m.pipeline_frontier
    if pipeline is None or not m._family_available("frontier"):
        return {**report, "status": "unavailable"}
    try:
        async with asyncio.timeout_at(deadline):
            for index in chosen:
                raw = await job.infer(
                    m._get_inference_executor(), pipeline.analyze, frames[index],
                )
                gamma = results[index]
                if views := gamma.get("views"):
                    # The larger model has seen one photo. Which one is all that is left to say.
                    raw = {**raw, "views": {**views, "agree": None, "lead": (deciding or {}).get(index, 0)}}
                job.publish(index, _payload(raw, "frontier"))
                report["frames"].append({
                    "index": index,
                    "gamma_class": gamma.get("class_name"),
                    "gamma_confidence": gamma.get("confidence"),
                    "gamma_verdict_status": gamma.get("verdict_status"),
                })
    except TimeoutError:
        return {**report, "status": "timeout"}
    except Exception:  # noqa: BLE001 - a second opinion never fails the pass
        return {**report, "status": "partial" if report["frames"] else "failed"}
    return {**report, "status": "ran"}


async def _name_plant(
    m, request: Request, live_pass, contents: bytes, media_type: str | None,
    organ: str, locale: str, job: Job,
) -> None:
    m._count_live_lookup_try(live_pass)

    async def release(attempted: bool | None) -> None:
        # Called for a lookup that was charged. A refunded one has cost nothing.
        job.paid = not await m._release_live_pass_if_no_upstream_attempt(
            request, live_pass, upstream_attempted=attempted,
        )

    response = await analysis.identify_admitted(
        m, request,
        # The request's own upload is closed when the request ends.
        FormFile(
            io.BytesIO(contents), size=len(contents),
            headers=Headers({"content-type": media_type or ""}),
        ),
        job.slot,
        client_ip=m._client_key(m._client_ip(request)), organ=organ, locale=locale,
        authorize=lambda: m._authorize_live_pass(request, live_pass, part="identify"),
        release=release,
        lookup=partial(m.plantnet.identify_species, remember=False),
    )
    job.publish(0, json.loads(bytes(response.body)))


class _Hold:
    """What a request holds while it uploads: an inference slot, or a place among a job's retries."""

    def __init__(self, m, request: Request):
        self._m, self._request = m, request
        self._slot: Any = None
        self._job: Job | None = None

    def __enter__(self) -> _Hold:
        return self

    def __exit__(self, *_: object) -> None:
        if self._slot is not None:
            self._slot.release()
        if self._job is not None:
            self._job.uploads -= 1

    def claim_slot(self) -> None:
        if self._slot is None:
            self._slot = self._m._claim_inference_slot(self._request)

    def join(self, job: Job) -> None:
        if job.uploads >= MAX_RETRY_UPLOADS:
            raise self._m._inference_busy(self._request)
        job.uploads += 1
        self._job = job

    def hand_over(self) -> Any:
        slot, self._slot = self._slot, None
        return slot


async def _job_for(
    m,
    request: Request,
    live_pass,
    part: str,
    *,
    read: Callable[[], Awaitable[list[bytes]]],
    prepare: Callable[[list[bytes]], Any],
    work: Callable[[Any, Job], Awaitable[None]],
    charge: Callable[[], Awaitable[object]] | None = None,
    counts: list[int] | None = None,
) -> Job:
    """The job for these photos: the one already there, or a new one that is paid for.

    Every refusal (used pass, daily limit, busy, form, quota) is raised here,
    before the caller answers. ``prepare`` runs in a thread, and only for photos
    that will be analysed. A retry holds no slot and spends no daily limit.
    ``counts`` says how the photos are grouped into leaves, one answer for each.
    Without ``charge`` the analysis comes first, so the daily limit is spent
    here; ``charge`` spends it itself.
    """
    jobs, key = m._live_jobs, (*live_pass.key, part)

    def refuse_used_pass(photos: bytes | None = None) -> None:
        # A failed confirmation runs again on what the pass has paid for, once
        # its photos turn out to be the same. A lookup that was spent does not.
        known = jobs.get(key)
        if part == "confirm" and known is not None and photos in (None, known.photos):
            return
        m._require_open_live_pass(live_pass, part=part)

    with _Hold(m, request) as hold:
        known = jobs.get(key)
        if known is not None and known.state is not State.FAILED:
            hold.join(known)
        else:
            refuse_used_pass()
            if known is None:
                m._require_daily_quota(m._live_quota, request, spend=False)
            hold.claim_slot()
        contents = await read()
        # The same photos grouped in another way are another batch.
        photos = digest(contents if counts is None else [*contents, bytes(counts)])
        try:
            job = jobs.match(key, photos)
            if job is None:
                refuse_used_pass(photos)
                hold.claim_slot()
                prepared = await asyncio.to_thread(prepare, contents)
                # The same photos may have arrived twice and be under way by now.
                job = jobs.match(key, photos)
            if job is None:
                refuse_used_pass(photos)
                known = jobs.get(key)
                if known is None or known.photos != photos:
                    m._require_daily_quota(m._live_quota, request, spend=charge is None)
                job = jobs.start(
                    key, photos, len(contents if counts is None else counts),
                    slot=hold.hand_over(), charge=charge,
                    work=lambda job: work(prepared, job),
                )
        except Conflict:
            raise m._live_pass_conflict(live_pass) from None
    await job.admitted()
    return job


async def _lines(job: Job) -> AsyncGenerator[bytes, None]:
    """The job as NDJSON: what is ready now, then every answer as it comes."""

    def line(event: str, **values: object) -> bytes:
        text = json.dumps(
            {"event": event, **values}, ensure_ascii=False, allow_nan=False, separators=(",", ":"),
        )
        return text.encode("utf-8") + b"\n"

    sent = [0] * len(job.results)
    yield line("accepted", frames=len(sent))
    while True:
        # Taken before reading, so an answer that lands while a line is on its
        # way out is seen on the next round.
        changed = job.changed
        for index, revision in enumerate(job.revisions):
            if revision > sent[index]:
                sent[index] = revision
                yield line("leaf", index=index, result=job.results[index])
        if changed.is_set():
            continue
        if job.state is State.DONE:
            yield line("done", frontier=job.report)
            return
        if error := job.error:
            yield line("error", detail=error.detail, retry=job.can_retry)
            return
        try:
            async with asyncio.timeout(HEARTBEAT_SECONDS):
                await changed.wait()
        except TimeoutError:
            yield line("wait")


def _pass_header(description: str) -> dict:
    return {
        "name": "X-Idempotency-Key",
        "in": "header",
        "required": False,
        "schema": {"type": "string", "format": "uuid"},
        "description": description,
    }


def register(router: APIRouter, m, manifest: Callable[[Path], dict]) -> None:
    live_access = m.deps.live_access(m)

    @router.post(
        "/live/confirm",
        dependencies=[Depends(m.community_bearer)],
        openapi_extra={
            "requestBody": _REQUEST_BODY,
            "parameters": [_pass_header(
                "The pass id: one UUID per live pass, kept across every retry of it.",
            )],
            "responses": {
                "200": {
                    "description": "The answers as JSON, or one event per line with Accept: " + NDJSON + ".",
                    "content": {
                        "application/json": {"schema": {}},
                        NDJSON: {"schema": {"type": "string"}},
                    },
                },
                "409": {"description": "This pass was already used, and there is no answer for these photos to repeat."},
            },
        },
    )
    async def live_confirm(request: Request, views: str | None = None, principal=Depends(live_access)):
        """Judge the 1-8 leaves of one live pass from their JPEG photos.

        ``views`` says how many photos each leaf has, one to three from
        different sides, such as ``3,3,2``: the frames are sent leaf by leaf, the
        best photo of a leaf first, and ``results`` has one answer per leaf.
        Without it every frame is a leaf of its own. When time runs short,
        second and third photos are left out before any leaf is.

        Gamma analyses every photo. The leaves it was least sure of, at most
        two, are analysed again by Frontier and its answer replaces Gamma's
        in ``results``; ``frontier`` reports which and why. The pass costs
        one ``live_scan`` unit, shared with ``/live/identify`` through the
        pass id in ``X-Idempotency-Key``.

        With ``Accept: application/x-ndjson`` the answer is a stream of
        events: ``accepted``, a ``leaf`` per answer (a later one for the same
        ``index`` replaces it), ``wait`` in a long silence, then ``done`` or
        ``error``. A refusal is an ordinary HTTP status in both forms.

        The same frames under the same pass id join the work that is running,
        repeat a finished answer for 15 minutes, or run again after a failure
        on the server's side, twice at most, all without a new charge. Other
        frames are 409.
        """
        if not await asyncio.to_thread(_ready, m, manifest):
            return JSONResponse({"available": False}, headers=_NO_STORE)
        counts = _leaf_views(views)
        live_pass = m._live_pass_id(request, principal)

        async def charge() -> None:
            await m._authorize_live_pass(request, live_pass, part="confirm")
            # Many people can share one address. A pass that was refused must
            # not use up what the others there have left.
            m._live_quota.try_consume(m._client_key(m._client_ip(request)))

        job = await _job_for(
            m, request, live_pass, "confirm",
            read=lambda: _read_frames(request, counts),
            prepare=lambda frames: _by_leaf(_decode_frames(m, frames), counts),
            # Several photos of a leaf only come from apps that read the stream, which has no silent minute.
            work=lambda leaves, job: _confirm(
                m, leaves, job, m.LIVE_PASS_TIMEOUT if counts is None else m.LIVE_VIEWS_TIMEOUT,
            ),
            charge=charge,
            counts=counts,
        )
        if NDJSON in request.headers.get("accept", "").lower():
            return StreamingResponse(_lines(job), media_type=NDJSON, headers=_STREAM_HEADERS)
        await job.answered()
        return JSONResponse(
            {"available": True, "results": job.results, "frontier": job.report},
            headers=_NO_STORE,
        )

    @router.post(
        "/live/identify",
        dependencies=[Depends(m.community_bearer)],
        openapi_extra={
            "parameters": [_pass_header("The pass id, the same one sent to /live/confirm.")],
            "responses": {"409": {"description": "This pass was already identified."}},
        },
    )
    async def live_identify(
        request: Request,
        image: FormFile = File(...),
        organ: str = "auto",
        locale: str = "en",
        principal=Depends(live_access),
    ):
        """Name the plant of one live pass from its wide frame.

        The PlantNet path of ``/api/identify`` (not-a-plant gate, cache,
        per-IP PlantNet allowance), charged to the pass's ``live_scan`` unit
        instead of ``plant_identification``. A cache hit claims nothing. One
        PlantNet lookup per pass id: the same photo gets the same answer again
        for 15 minutes, another photo is 409. A photo that is not a plant
        leaves the lookup open, for at most three analyses per pass.
        """
        if not await asyncio.to_thread(_ready, m, manifest):
            return JSONResponse({"available": False}, headers=_NO_STORE)
        live_pass = m._live_pass_id(request, principal)

        async def read() -> list[bytes]:
            return [await m._read_upload(image)]

        job = await _job_for(
            m, request, live_pass, "identify",
            read=read,
            prepare=lambda contents: contents[0],
            work=lambda contents, job: _name_plant(
                m, request, live_pass, contents, image.content_type, organ, locale, job,
            ),
        )
        await job.answered()
        return JSONResponse(job.results[0], headers=_NO_STORE)
