"""SigLIP 2 ViT-B/32 @256 as a gamma bundle (lab-notes lever 2). Compare with the default run's gamma bundle."""
EDITS = [
    (2, "TRAIN_MODE = 'combined'\nTRAIN_MODES = {", "TRAIN_MODE = 'siglip2_gamma'\nTRAIN_MODES = {"),
]
