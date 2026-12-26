"""Per-channel dynamic INT8 (lab-notes lever 5), server bundle only. Compare the
INT8-versus-FP32 drift and the shipped graph with the default run's gamma bundle."""
EDITS = [
    (2, "TRAIN_MODE = 'combined'\nTRAIN_MODES = {", "TRAIN_MODE = 'gamma'\nTRAIN_MODES = {"),
    (14, "int8_onnx, weight_type=QuantType.QInt8)",
         "int8_onnx, weight_type=QuantType.QInt8, per_channel=True)"),
]
