# Lab notes: measurements and research, dated

Each entry states its instrument. A CPU screen is a hint for a GPU run, never release
evidence. Literature items carry the date they were read; re-check a licence or a
version before relying on it. Add new entries at the top of their section.

## Backbone screen (2026-12-14)

**Instrument.** `scripts/backbone_probe.py`: frozen features of whole images at the
serving view, linear probe, 5-fold cross-validation grouped by capture family, 3
seeds, all 3,944 supplement v9 photos train the probe, the 2,312 `eval_ok` rows
(2,292 families) are scored out of fold. Macro-F1 over the five classes with real
support (gray mold, scorch, leaf spot, nutrient, powdery mildew). Differences are a
paired family bootstrap against the first row.

What it cannot see: LoRA adaptation, detector crops, the public sources, the vote.
The baseline's accuracy (0.845) matches the notebook's own §3 linear probe, which is
the one cross-check available.

<!-- screen-table:start -->
| Arm | Params | Supported macro-F1 | Accuracy | Δ macro-F1 vs baseline [95 % CI] | CPU ms per image (1 / 4 threads) | Licence |
|---|---|---|---|---|---|---|
| DINOv2 ViT-S/14 @224 (gamma at screening) | 21.6 M | 0.841 | 0.845 | baseline | 130 / 53 | Apache-2.0 |
| DINOv2 ViT-S/14 @224, registers | 21.6 M | 0.833 | 0.829 | -0.010 [-0.030, +0.008] | 123 / 46 | Apache-2.0 |
| DINOv2 ViT-S/14 @336 | 21.8 M | 0.869 | 0.868 | +0.020 [+0.005, +0.035] | 297 / 95 | Apache-2.0 |
| DINOv2 ViT-B/14 @224 (frontier at screening) | 85.7 M | 0.862 | 0.859 | +0.021 [+0.003, +0.040] | 412 / 123 | Apache-2.0 |
| DINOv3 ViT-S/16 @224 | 21.6 M | 0.866 | 0.859 | +0.017 [-0.001, +0.035] | 104 / 45 | DINOv3 licence |
| DINOv3 ViT-S/16 @256 | 21.6 M | 0.871 | 0.863 | +0.028 [+0.010, +0.046] | 135 / 50 | DINOv3 licence |
| DINOv3 ViT-S+/16 @224 | 28.7 M | 0.869 | 0.863 | +0.025 [+0.009, +0.042] | 130 / 49 | DINOv3 licence |
| DINOv3 ViT-B/16 @224 | 85.6 M | 0.886 | 0.875 | +0.041 [+0.024, +0.058] | 344 / 106 | DINOv3 licence |
| PE-core ViT-S/16 @224 (pooled) | 23.4 M | 0.855 | 0.849 | +0.007 [-0.012, +0.028] | 104 / 42 | Apache-2.0 |
| SigLIP 2 ViT-B/32 @256 (pooled) | 94.6 M | 0.889 | 0.880 | +0.042 [+0.024, +0.061] | 151 / 50 | Apache-2.0 |
| SigLIP 2 ViT-B/16 @224 (pooled) | 92.9 M | 0.910 | 0.899 | +0.063 [+0.045, +0.081] | 341 / 104 | Apache-2.0 |
| RepViT-M1 @224 | 4.7 M | 0.800 | 0.792 | -0.033 [-0.055, -0.013] | 54 / 27 | Apache-2.0 |
| EfficientViT-B0 @224 | 2.1 M | 0.783 | 0.777 | -0.060 [-0.083, -0.039] | 11 / 10 | Apache-2.0 |
| MobileNetV3-Small @224 (the student's backbone) | 1.5 M | 0.783 | 0.781 | -0.063 [-0.085, -0.040] | 6.5 / 5.8 | Apache-2.0 |
| MobileNetV4-Conv-Small @224 | 2.5 M | 0.782 | 0.776 | -0.072 [-0.095, -0.049] | 11 / 8.4 | Apache-2.0 |
<!-- screen-table:end -->

How to read it:

- Latency is torch fp32 on this session's CPU, batch 1, random input, median of 15.
  It ranks arms; it is not the server's number (that is ONNX INT8, see below).
- "Pooled" arms use the model's own attention-pooled embedding. SigLIP 2 B/16 read
  from its first token scores 0.554: an attention-pooled model has no usable CLS.
- The mobile rows are ImageNet features, not a distilled student, so they say which
  student backbone starts closer, not how a student will score. MobileNetV4 starts
  no better than MobileNetV3; RepViT-M1 starts 3 points closer at 8 times the cost.
- All-class disease macro-F1 of the baseline is 0.696 with a 95 % half-width of
  0.097 (6 pest rows, 2 viral), which is why the table reads the supported classes.

## Other measurements

- **Training memory (2026-12-14, CPU fp32, one step, the §4 shape: LoRA r16 on the
  last 8 blocks).** ViT-S/14 @224: about 60 MB per image, 0.94 M trainable of 22.6 M
  parameters. ViT-B/14 @224: about 120 MB per image, 1.87 M trainable of 87.6 M.
  At 336 px the patch count grows by 2.25×. GPU memory also depends on the
  attention kernel, precision and microbatch. The current Frontier recipe uses
  32 images per backward pass at 336 px and 128 per update.
- **INT8 of the encoder (2026-12-14, ONNX Runtime 1.32 on this CPU, DINOv2 ViT-S/14,
  the §6 export path, 400 supplement photos).** FP32: 86.6 MB, 116 ms per image on
  one thread, 41 ms on four. Dynamic INT8 as §6 does it: 22.3 MB, 49 ms and 25 ms,
  so about 2.4 times faster on one thread and 1.6 times on four. Embedding cosine
  to FP32: mean 0.980, minimum 0.893; 76 % of photos keep their FP32 nearest
  neighbour. With `per_channel=True`: same size and speed, mean 0.993, minimum
  0.980, 85 % keep the neighbour. Quantising MatMul only changes nothing useful.
  Torch against FP32 ONNX differs by 3e-5 at most.
- **Temperature fit (2026-12-14, synthetic logits with a known optimum).** The old
  fixed-step `LBFGS(lr=0.05, max_iter=50)` stopped 4.8 % below to 8.1 % above the
  optimal T. With `lr=1.0, max_iter=200, line_search_fn='strong_wolfe'` it matches the
  optimum to three decimals. The notebook now uses the second.
- **Thin eval classes (2026-12-14, v9 manifest).** `evaluation.md`, "Thin classes".
- **Supplement preflight (2026-12-14).** `kagglehub.dataset_download(slug,
  path='manifest.csv')` fetches one file in seconds and leaves the whole-dataset cache
  marker untouched, so the later full download is unaffected.
- **DataLoader pool cost (2026-12-14, CPU, torch 2.15, fork workers, 1,536 synthetic
  1600x1200 JPEGs, batch 128 at 224 px, `prefetch_factor=2`, a 4-core 16 GB
  container).** Unique memory (USS) of an idle persistent pool: 0.36 to 0.51 GB for 6
  workers, 0.74 to 0.75 GB for 12, so 60 to 85 MB per worker. While a pass runs: 0.65
  to 0.74 GB for 6 and 1.3 GB for 12. Peak `/dev/shm`: 0.44 to 0.52 GB for 6, 0.59 to
  0.96 GB for 12, on a CPU that could not keep the prefetch queues full; the bound is
  workers x 2 x 74 MB. Idle pools are therefore not what limits a 32 GB machine;
  shared memory is the thing to check on a container. Not measured: the real kernel
  (CUDA loaded), the detector's loader, the distillation loader.
- **Client resize against the training resize (2026-12-18, CPU, the 2.7.6 Aqua student
  ONNX from #32, the 18 guide photos plus two 520 px screenshot crops, each enlarged
  with LANCZOS to a 1500 or 2000 px long edge to match the app's decode).** Pillow
  BILINEAR (what `T.Resize` does on a PIL image) against a one-step four-tap bilinear
  sample (Android `createScaledBitmap`, iOS `.low` interpolation): mean total variation
  between the two class distributions 0.11 at the native size, 0.15 at 1500 px and
  0.17 at 2000 px, top-1 changed on 3, 4 and 4 of 20, mostly to `not_a_plant` or the
  wrong pest class. Enlarging adds no detail, so a real camera decode aliases more.
  Any client that feeds a model must resize like Pillow (`PilResize.kt`), not like the
  platform's bitmap scaler.
- **Served members on two wide pot shots (2026-12-18, CPU, #32 gamma INT8 through
  `pipeline.analyze`, screenshot crops at 520 px).** Area-weighted vote: four leaf crops
  weigh 0.25 together against the frame's 1.0. Scindapsus with brown leaves: every crop
  diseased (leaf spot 0.36 to 0.65), frame healthy 0.87, served healthy 0.715; equal
  vote leaf spot 0.40, crops alone leaf spot 0.49. Banana: largest crop healthy 0.96,
  served healthy 0.79 with a scorch suspicion. Two photos are a hint for a wide-shot
  slice, not evidence against the vote (`docs/ROADMAP.md`, P1).

## Licences that constrain choices (read 2026-12-14)

- **DINOv2:** code and weights Apache-2.0. No constraint.
- **DINOv3:** Meta's own "DINOv3 License", not Apache. Commercial use is allowed, but
  the licence travels with the weights and with derivatives (a LoRA-merged ONNX graph
  is one), a copy and a "Built with DINOv3" notice are required, and it carries
  trade-control and termination terms. Weights are gated behind an access request.
  Have the full text read before a DINOv3 bundle ships.
- **Ultralytics (the Stage 1 detector):** AGPL-3.0 or a paid Enterprise licence, and
  Ultralytics states that models trained with it are AGPL by default. A closed app
  serving a YOLOv8 detector is a licensing exposure today. Apache-2.0 alternatives of
  similar size: RF-DETR (Nano to Large) and D-FINE-N. Neither has been tried here;
  CPU latency and ONNX export need measuring first.
- **Students:** MobileNetV3 and MobileNetV4 timm weights are Apache-2.0.
- **Other encoders looked at:** SigLIP 2 and Perception Encoder are Apache-2.0; TIPS
  is Apache-2.0 code with its other materials under CC-BY-4.0; BioCLIP 2 (MIT) has no small size and is
  weak on disease benchmarks; RADIO's code is non-commercial.

## Tooling facts (read 2026-12-14)

- torch 2.15 is current. `torch.onnx.export` defaults to the dynamo exporter since 2.9
  and no longer falls back silently since 2.10. §6 pins `dynamo=False` with
  `dynamic_axes`; §5 uses the default. `dynamic_axes` means nothing on the dynamo
  path (`dynamic_shapes` replaces it), so do not copy arguments between the two.
- RTX 50-series (`sm_120`) needs torch 2.7 or later built for CUDA 12.8 or later.
- The Aqua converter does not depend on the kernel's Python: it runs in its own
  CPython 3.12 environment.
- vast.ai (docs read 2026-12-14): CPU, RAM and `/dev/shm` are assigned in proportion to
  the instance's share of the machine's GPUs; the disk size is fixed at creation; a
  stopped instance keeps its disk and a destroyed one loses it; template environment
  variables reach Jupyter only when the image writes them to `/etc/environment` (Vast's
  own images do). Their PyTorch image has torch and torchvision in `/venv/main` (conda,
  with pip) and works in `/workspace`. Whether the image size counts against the disk
  allocation is not stated.
- onnx2tf 1.28.8 and TensorFlow 2.19 are pinned for the Aqua export and are several
  releases behind upstream. The pin is deliberate: the §1 preflight tests that exact
  pair. Move both together and only with the preflight green.
- ONNX Runtime's own guidance: dynamic quantisation for transformers, static for
  CNNs. Per-channel on AVX2/AVX512 generally needs `reduce_range`.

## Methods worth knowing (read 2026-12-14)

- **Split-conformal coverage** given the calibration set is Beta-distributed; the
  bands are tabulated in `evaluation.md`.
- **Temperature and conformal interact:** temperature scaling tends to enlarge
  APS/RAPS sets while improving class-conditional coverage (Dabah and Tirer, 2025).
  Judge a temperature change by set size and coverage together.
- **Mahalanobis++** (L2-normalise the features, then Mahalanobis distance) beat k-NN
  on average over 44 ImageNet models, most clearly on near-OOD. DINOv2 was not among
  them. It is the obvious comparator for the k-NN bank in `ood.py`: same embeddings,
  no new artefact type beyond a mean and a covariance.
- **Clustered standard errors and paired differences** (Miller, 2024): ignoring
  clusters understates the error by up to about three times. The family bootstrap in
  `eval_bootstrap.py` is the same idea.
- **LoRA variants** (DoRA, rsLoRA, PiSSA): tuned head to head they land within about a
  point of plain LoRA. Not worth a run before the levers below.

## Levers, in the order the evidence supports

Each is one knob and one GPU run, judged by the paired comparison in `evaluation.md`.
Read `docs/ROADMAP.md` "Settled" first.

<!-- levers:start -->
1. **Input 336 px on DINOv2.** The frozen ViT-S screen measured +0.020.
   Gamma and Frontier now default to 336 px. The table above measured
   ViT-B at 224 only. Use `frontier_224.py` for a matched comparison.
2. **SigLIP 2 ViT-B/32 at 256 px as gamma.** +0.042 at the latency of the
   224 px ViT-S/14, Apache-2.0. Costs: four times the weights (about 95 MB INT8 instead of
   22), a timm loader path beside the torch.hub one in §4, and the pooled embedding
   feeding the head and the OOD bank instead of CLS.
3. **SigLIP 2 ViT-B/16 at 224 px as frontier.** The strongest arm (+0.063) and ahead
   of the tested DINOv2 ViT-B/14 at 224 px (+0.021) at lower latency. Same
   loader and pooling work as item 2, so do them together.
4. **DINOv3 ViT-S/16 at 256 px.** +0.028 at unchanged cost and size, but under the
   DINOv3 licence above, with an ONNX export that must pass parity (RoPE buffers are
   a known drift source). Take it only if items 2 and 3 fail after LoRA.
5. **Per-channel INT8** (see "Other measurements"). One argument in §6; judge by the
   existing INT8-versus-FP32 paired comparison.
6. **`USE_REGISTERS`.** No gain on frozen features here and none in the DINOv2
   paper's classification numbers. Drop unless dense features start to matter.
7. **A different student backbone.** Nothing in the screen argues for one.
<!-- levers:end -->

## What a GPU run must answer (a CPU cannot)

- Whether a frozen-feature gain survives LoRA adaptation: adapters can close a gap
  that a linear probe sees.
- Served numbers: crops, vote, temperature, conformal set size, OOD gate.
- Student quality after distillation, and TFLite parity.
- Anything about the detector.
