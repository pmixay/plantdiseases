"""Repeat the default recipe on the verified §2 corpus from corpus_write.py."""
EDITS = [
    (2, "CORPUS_SNAPSHOT_MODE = 'off'", "CORPUS_SNAPSHOT_MODE = 'read'"),
    (2, "CORPUS_SNAPSHOT_DIR = ''", "CORPUS_SNAPSHOT_DIR = '/plantvision/corpus/s0'"),
]
