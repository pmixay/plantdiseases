"""Cross-source SupCon arm, weight 0.1, server bundle only (ROADMAP P3).
Compare with the default run's gamma bundle (2.7.6-default)."""
EDITS = [
    (2, "TRAIN_MODE = 'combined'\nTRAIN_MODES = {", "TRAIN_MODE = 'gamma'\nTRAIN_MODES = {"),
    (10, "CROSS_SOURCE_SUPCON_WEIGHT = 0.0\n", "CROSS_SOURCE_SUPCON_WEIGHT = 0.1\n"),
]
