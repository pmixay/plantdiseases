"""Soft crop consistency hypothesis against the same-seed default gamma bundle."""
EDITS = [
    (2, "TRAIN_MODE = 'combined'\nTRAIN_MODES = {", "TRAIN_MODE = 'gamma'\nTRAIN_MODES = {"),
    (10, "CROP_CONSISTENCY_WEIGHT = 0.0\n", "CROP_CONSISTENCY_WEIGHT = 0.25\n"),
]
