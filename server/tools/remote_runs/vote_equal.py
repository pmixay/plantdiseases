"""Compare the pre-2.7.6 equal crop vote with the default run's gamma bundle.

No vote is declared in classes.json and §6 calibrates on single images.
"""
EDITS = [
    (2, "TRAIN_MODE = 'combined'\nTRAIN_MODES = {", "TRAIN_MODE = 'gamma'\nTRAIN_MODES = {"),
    (2, "SERVE_VOTE = {'rule': 'area_weighted_mean', 'frame_weight': 1.0}\n", "SERVE_VOTE = None\n"),
]
