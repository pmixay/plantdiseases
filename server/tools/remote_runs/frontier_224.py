"""ViT-B/14 at 224 px. Compare with frontier.py on the same corpus and seed."""
EDITS = [
    (2, "TRAIN_MODE = 'combined'\nTRAIN_MODES = {", "TRAIN_MODE = 'frontier'\nTRAIN_MODES = {"),
    (2, "SERVED_PASS_WORKERS = 1", "SERVED_PASS_WORKERS = 0"),
    (2, "'frontier': {'hub_id': 'dinov2_vitb14', 'img_size': 336,",
        "'frontier': {'hub_id': 'dinov2_vitb14', 'img_size': 224,"),
]
