"""Frontier 336 with the smoothed INT8 candidate. The unchanged §6 drift gate decides if it ships."""
EDITS = [
    (2, "TRAIN_MODE = 'combined'\nTRAIN_MODES = {", "TRAIN_MODE = 'frontier'\nTRAIN_MODES = {"),
    (2, "SERVED_PASS_WORKERS = 1", "SERVED_PASS_WORKERS = 0"),
    (2, "INT8_RECIPE = 'dynamic'", "INT8_RECIPE = 'smooth-mixed'"),
]
