"""ViT-B/14 at 336 px with §6 batch reuse. Baseline for Frontier runs."""
EDITS = [
    (2, "TRAIN_MODE = 'combined'\nTRAIN_MODES = {", "TRAIN_MODE = 'frontier'\nTRAIN_MODES = {"),
    (2, "SERVED_PASS_WORKERS = 1", "SERVED_PASS_WORKERS = 0"),
]
