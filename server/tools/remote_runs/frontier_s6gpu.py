"""Frontier 336 with optional CUDA evaluation in an isolated §6 interpreter."""
EDITS = [
    (2, "TRAIN_MODE = 'combined'\nTRAIN_MODES = {", "TRAIN_MODE = 'frontier'\nTRAIN_MODES = {"),
    (2, "SERVED_PASS_WORKERS = 1", "SERVED_PASS_WORKERS = 0"),
    (2, "S6_EVAL_PROVIDER = 'cpu'", "S6_EVAL_PROVIDER = 'cuda_fp32'"),
]
