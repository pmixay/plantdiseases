"""Publish the default run's private §2 corpus once for corpus_read.py."""
EDITS = [
    (2, "CORPUS_SNAPSHOT_MODE = 'off'", "CORPUS_SNAPSHOT_MODE = 'write'"),
    (2, "CORPUS_SNAPSHOT_DIR = ''", "CORPUS_SNAPSHOT_DIR = '/plantvision/corpus/s0'"),
]
