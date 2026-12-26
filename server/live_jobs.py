"""The work of a live pass, kept apart from the connections that watch it.

``/live/confirm`` and ``/live/identify`` each run as one background job per
pass. A phone that loses its connection sends the same photos under the same
pass id and is shown the same job, so a retry costs no unit and repeats no
inference. The answers stay in this process only: ``ANSWER_SECONDS`` after the
job ends, for at most ``MAX_PASSES`` passes, never on disk and never in a log.
The photos belong to the running work and are dropped with it.

Everything here runs on the event loop, and nothing awaits between looking a
job up and starting it, so two requests for one pass cannot both start one.
"""

from __future__ import annotations

import asyncio
import enum
import hashlib
import logging
from collections import OrderedDict
from collections.abc import Awaitable, Callable, Iterable
from concurrent.futures import Executor, Future
from functools import partial
from typing import Any

from fastapi import HTTPException

ANSWER_SECONDS = 15 * 60
MAX_PASSES = 200
# The first run and two more after a failure on the server's side.
MAX_RUNS = 3

logger = logging.getLogger("plantdiseases")

# Who pays for the pass (all guests are one here), its id, and which of its two
# requests this is.
Key = tuple[str, str, str]


class Conflict(Exception):
    """The pass is busy with other photos, or has used every run it has."""


class State(enum.Enum):
    CHARGING = "charging"
    REFUSED = "refused"  # the pass was not paid for, so nothing ran
    RUNNING = "running"
    DONE = "done"
    FAILED = "failed"


def digest(parts: Iterable[bytes]) -> bytes:
    """SHA-256 over the photos in order, each with its length."""
    whole = hashlib.sha256()
    for part in parts:
        whole.update(len(part).to_bytes(8, "big"))
        whole.update(part)
    return whole.digest()


class Job:
    """One batch of photos on its way to an answer, watched by any number of requests."""

    def __init__(self, photos: bytes, size: int):
        self.photos = photos
        self.state = State.CHARGING
        self.results: list[dict | None] = [None] * size
        # Counts the answers given for each photo, so a watcher sends only what is new.
        self.revisions = [0] * size
        self.report: dict = {}
        self.runs = 0
        # This work was charged to its pass.
        self.paid = False
        # Retries being received now. They hold no inference slot.
        self.uploads = 0
        # Replaced whenever something changes. A watcher takes it before it reads.
        self.changed = asyncio.Event()
        self.slot: Any = None
        self.task: asyncio.Task[None] | None = None
        self._error: HTTPException | None = None
        self._inflight: Future[dict] | None = None
        self._expiry: asyncio.TimerHandle | None = None

    @property
    def can_retry(self) -> bool:
        return self.runs < MAX_RUNS

    @property
    def error(self) -> HTTPException | None:
        """A fresh copy: a raised exception keeps every frame it passed through."""
        kept = self._error
        return kept and HTTPException(kept.status_code, kept.detail, kept.headers)

    def publish(self, index: int, result: dict) -> None:
        self.results[index] = result
        self.revisions[index] += 1
        self._notify()

    async def infer(self, executor: Executor, analyze: Callable[..., dict], photo) -> dict:
        """One photo on the inference executor, so other requests' photos take turns."""
        self._inflight = executor.submit(analyze, photo)
        return await asyncio.wrap_future(self._inflight)

    async def admitted(self) -> None:
        """Wait until the pass is paid for; raises the refusal when it is not."""
        while self.state is State.CHARGING:
            await self.changed.wait()
        if self.state is State.REFUSED and (refusal := self.error):
            raise refusal

    async def answered(self) -> None:
        """Wait for every answer; raises when the work failed."""
        while self.state in (State.CHARGING, State.RUNNING):
            await self.changed.wait()
        if error := self.error:
            raise error

    def _notify(self) -> None:
        self.changed.set()
        self.changed = asyncio.Event()

    def _move(self, state: State, error: HTTPException | None = None) -> None:
        self.state, self._error = state, error
        self._notify()

    def _give_back_slot(self) -> None:
        # A thread cannot be stopped: after a timeout its photo is still on the
        # executor, and the slot stays taken until it comes off.
        slot, inflight = self.slot, self._inflight
        self.slot = self._inflight = None
        if inflight is None or inflight.done():
            slot.release()
        else:
            inflight.add_done_callback(lambda _: slot.release())


class Jobs:
    """The running and recently answered jobs of this process."""

    def __init__(self) -> None:
        self._jobs: OrderedDict[Key, Job] = OrderedDict()

    def __len__(self) -> int:
        return len(self._jobs)

    def get(self, key: Key) -> Job | None:
        return self._jobs.get(key)

    def match(self, key: Key, photos: bytes) -> Job | None:
        """The job these photos can watch, or None when work has to start.

        Raises ``Conflict`` while other photos are being judged and when no run
        is left. Whether other photos may follow a finished job is for the
        pass's own record to say.
        """
        job = self._jobs.get(key)
        if job is None:
            return None
        if job.photos != photos:
            if job.state in (State.CHARGING, State.RUNNING):
                raise Conflict
            return None
        if job.state is not State.FAILED:
            return job
        if not job.can_retry:
            raise Conflict
        return None

    def start(
        self,
        key: Key,
        photos: bytes,
        size: int,
        *,
        slot,
        work: Callable[[Job], Awaitable[None]],
        charge: Callable[[], Awaitable[object]] | None = None,
    ) -> Job:
        """Run ``work`` for new photos, or again for failed ones without ``charge``.

        Call it when ``match`` found nothing to watch. The job owns ``slot``
        from here. Photos answered before a failure keep their answers.
        """
        job = self._jobs.get(key)
        if job is not None:
            self._stop_expiry(job)
        if job is None or job.photos != photos:
            job = self._jobs[key] = Job(photos, size)
        else:
            charge = None
        job.runs += 1
        job.slot = slot
        job._move(State.RUNNING if charge is None else State.CHARGING)
        job.task = asyncio.create_task(self._run(key, job, work, charge))
        return job

    async def _run(
        self,
        key: Key,
        job: Job,
        work: Callable[[Job], Awaitable[None]],
        charge: Callable[[], Awaitable[object]] | None,
    ) -> None:
        state, error = State.FAILED, None
        try:
            if charge is not None:
                state = State.REFUSED
                await charge()
                job.paid = True
                state = State.FAILED
                job._move(State.RUNNING)
            await work(job)
            state = State.DONE
        except asyncio.CancelledError:
            error = HTTPException(503, "live_analysis_failed")
            raise
        except HTTPException as exc:
            if exc.status_code >= 500:
                # A stream has already said 200, so the access log cannot tell.
                logger.warning("Live pass job failed: %s", exc.detail)
            error = HTTPException(exc.status_code, exc.detail, exc.headers)
        except Exception:
            logger.exception("Live pass job failed")
            error = HTTPException(500, "live_analysis_failed")
        finally:
            job.task = None
            job._move(state, error)
            job._give_back_slot()
            if state is State.REFUSED or (error is not None and error.status_code < 500):
                # The request was refused, the photos were not judged: the pass
                # may send something else.
                self._drop(key, job)
            else:
                self._keep(key, job)

    def _keep(self, key: Key, job: Job) -> None:
        """Hold the outcome for a while; the oldest finished jobs make room.

        Passes that were charged nothing go first: anybody can send photos that
        cost nothing, and they must not push out an answer somebody paid for.
        """
        self._jobs.move_to_end(key)
        job._expiry = asyncio.get_running_loop().call_later(
            ANSWER_SECONDS, partial(self._drop, key, job),
        )
        while len({kept[:2] for kept in self._jobs}) > MAX_PASSES:
            finished = [(k, j) for k, j in self._jobs.items() if j._expiry is not None]
            if not finished:
                return
            paid = {k[:2] for k, j in self._jobs.items() if j.paid}
            self._drop(*min(finished, key=lambda item: item[0][:2] in paid))

    def _drop(self, key: Key, job: Job) -> None:
        self._stop_expiry(job)
        if self._jobs.get(key) is job:
            del self._jobs[key]

    @staticmethod
    def _stop_expiry(job: Job) -> None:
        if job._expiry is not None:
            job._expiry.cancel()
            job._expiry = None

    async def close(self) -> None:
        """Stop the running jobs and forget every answer (server shutdown)."""
        running = [job.task for job in self._jobs.values() if job.task is not None]
        for task in running:
            task.cancel()
        await asyncio.gather(*running, return_exceptions=True)
        for key, job in list(self._jobs.items()):
            self._drop(key, job)
