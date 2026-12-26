"""SigLIP 2 ViT-B/16 @224 as a frontier bundle (lab-notes lever 3). Compare with frontier_224.py's bundle."""
EDITS = [
    (2, "TRAIN_MODE = 'combined'\nTRAIN_MODES = {", "TRAIN_MODE = 'siglip2_frontier'\nTRAIN_MODES = {"),
]
