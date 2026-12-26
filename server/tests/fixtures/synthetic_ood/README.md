# Synthetic non-plant smoke test

Nine tiles from one AI-generated sheet. Keep these test inputs out of training,
Kaggle, T and all release metrics. The builder counts distinct images, but
these share a generation process. They provide no independent sessions.

From the repository root, run
`python -m server.tools.build_ood_benchmark --config server/tests/fixtures/synthetic_ood/sources.json --min-clusters-per-class 1 --out /tmp/synthetic-ood`.
The reduced minimum applies only to this fixture.

Aqua 2.7.5 raw classifier, SHA-256
`317f0cd99ef6b6f19f326e6bb27582002a35623b8d367e52ebf8021aa45c7373`,
LiteRT CPU, bilinear short side 235 and centre crop 224, manifest normalization,
no blur prefilter. The classifier rejected gloves, pot, soap and soil. It
predicted healthy for cushion, hose, origami, plastic and satin. The server
pipeline and its detector were not involved.
