"""ViT-S/14 with registers, server bundle only. Compare with the default run's gamma bundle."""
EDITS = [
    (2, "TRAIN_MODE = 'combined'\nTRAIN_MODES = {", "TRAIN_MODE = 'gamma'\nTRAIN_MODES = {"),
    (10, "USE_REGISTERS = False", "USE_REGISTERS = True"),
]
