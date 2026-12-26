"""ViT-S/14 at the pre-2.7.6 224 px, server bundle only. Compare with the default run's gamma bundle."""
EDITS = [
    (2, "TRAIN_MODE = 'combined'\nTRAIN_MODES = {", "TRAIN_MODE = 'gamma'\nTRAIN_MODES = {"),
    (2, "'gamma':    {'hub_id': 'dinov2_vits14', 'img_size': 336,",
        "'gamma':    {'hub_id': 'dinov2_vits14', 'img_size': 224,"),
]
