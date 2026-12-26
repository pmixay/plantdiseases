"""The AI disk cache deletes entries whose TTL has passed.

An expired entry used to be ignored on read but left on disk for good, so a
cache of keys nobody asked for again only ever grew.
"""

import json
import os
import time

import pytest

import ai_services

TTL = 100.0


@pytest.fixture
def cache(tmp_path):
    made = ai_services._DiskCache("sweep-test", ttl_seconds=TTL)
    made.dir = tmp_path / "sweep-test"
    return made


def _age(path, seconds: float) -> None:
    """Make ``path`` look written ``seconds`` ago, inside and out."""
    saved_at = time.time() - seconds
    if path.suffix == ".json":
        envelope = json.loads(path.read_text(encoding="utf-8"))
        envelope["saved_at"] = saved_at
        path.write_text(json.dumps(envelope), encoding="utf-8")
    os.utime(path, (saved_at, saved_at))


def test_reading_an_expired_entry_deletes_it(cache):
    cache.put("old", {"n": 1})
    path = cache._path("old")
    _age(path, TTL + 5)

    assert cache.get("old") is None
    assert not path.exists()


def test_a_fresh_entry_is_kept_and_served(cache):
    cache.put("fresh", {"n": 2})
    _age(cache._path("fresh"), TTL - 50)

    assert cache.get("fresh") == {"n": 2}
    assert cache._path("fresh").exists()


def test_sweep_deletes_expired_entries_nobody_reads_again(cache):
    for key in ("a", "b", "keep"):
        cache.put(key, {"key": key})
    _age(cache._path("a"), TTL + 1)
    _age(cache._path("b"), TTL * 3)
    abandoned = cache.dir / "crashed-writer.tmp"
    abandoned.write_text("{", encoding="utf-8")
    _age(abandoned, ai_services._DISK_STALE_TMP_SECONDS + 1)
    in_flight = cache.dir / "writer-in-progress.tmp"
    in_flight.write_text("{", encoding="utf-8")
    other = cache.dir / "notes.txt"
    other.write_text("not a cache file", encoding="utf-8")
    _age(other, TTL * 10)

    cache._next_sweep = 0.0  # the interval has passed
    cache.put("new", {"key": "new"})  # any use of the cache runs the sweep

    assert not cache._path("a").exists()
    assert not cache._path("b").exists()
    assert not abandoned.exists()
    assert cache._path("keep").exists()
    assert cache._path("new").exists()
    assert in_flight.exists()
    assert other.exists()


def test_sweep_runs_at_most_once_per_interval(cache, monkeypatch):
    cache.put("a", {"n": 1})  # first use: one sweep
    scans = []
    real_scandir = os.scandir
    monkeypatch.setattr(
        ai_services.os, "scandir", lambda path: scans.append(path) or real_scandir(path)
    )

    for n in range(5):
        cache.put(f"k{n}", {"n": n})
        cache.get(f"k{n}")
    assert scans == []

    cache._next_sweep = 0.0
    cache.get("a")
    assert len(scans) == 1


def test_an_entry_rewritten_after_it_expired_survives_the_stale_read(cache):
    """A read that still holds the old content must not delete the file a
    writer has just replaced: the file's own age decides, not the old content."""
    cache.put("k", {"n": 1})
    path = cache._path("k")
    envelope = json.loads(path.read_text(encoding="utf-8"))
    envelope["saved_at"] = time.time() - TTL - 5
    path.write_text(json.dumps(envelope), encoding="utf-8")  # old content, fresh file

    assert cache.get("k") is None  # expired by its content
    assert path.exists()  # but the file is fresh, so it is not removed


def test_a_cache_without_ttl_never_deletes_entries(tmp_path):
    forever = ai_services._DiskCache("no-ttl", ttl_seconds=None)
    forever.dir = tmp_path / "no-ttl"
    forever.put("k", {"n": 1})
    _age(forever._path("k"), 10 * 365 * 24 * 3600)

    forever._next_sweep = 0.0
    assert forever.get("k") == {"n": 1}
    assert forever._path("k").exists()


def test_a_missing_folder_is_a_miss_not_an_error(tmp_path):
    empty = ai_services._DiskCache("never-used", ttl_seconds=TTL)
    empty.dir = tmp_path / "never-used"

    assert empty.get("anything") is None
