"""Seed replicate of the gamma teacher (SEED=1). With seed2.py it measures the
run-to-run spread every single-knob delta is read against."""
EDITS = [
    (2, "TRAIN_MODE = 'combined'\nTRAIN_MODES = {", "TRAIN_MODE = 'gamma'\nTRAIN_MODES = {"),
    (2, "SEED = 0\n", "SEED = 1\n"),
]
