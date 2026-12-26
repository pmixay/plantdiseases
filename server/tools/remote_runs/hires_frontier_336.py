"""Frontier 224 → 336, three extra epochs. Compare with straight 336 in frontier.py."""
EDITS = [
    (2, "TRAIN_MODE = 'combined'\nTRAIN_MODES = {", "TRAIN_MODE = 'frontier'\nTRAIN_MODES = {"),
    (2, "SERVED_PASS_WORKERS = 1", "SERVED_PASS_WORKERS = 0"),
    (2, "'frontier': {'hub_id': 'dinov2_vitb14', 'img_size': 336,",
        "'frontier': {'hub_id': 'dinov2_vitb14', 'img_size': 224,"),
    (2, "HIRES_FINETUNE = None",
        "HIRES_FINETUNE = {'img_size': 336, 'epochs': 3, 'lr_scale': 0.1, 'params': 'head+lora'}"),
]
