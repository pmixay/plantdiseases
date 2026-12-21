# Auditing Android live scans

Export one image-free JSON per completed pass before restarting or closing.
If sending to Gamma, wait for the result first. A pre-send and a post-send
export of the same pass can differ and count twice. Keep the files private.
Use a short local key for each physical plant, and put repeat passes of
that plant in the same split. Keep this key separate from accounts and devices.
Label physical leaves before scanning. During the pass, map on-screen IDs
to those leaves by hand. The live colours already reveal predictions and
the review shows only selected tracks. If a track switches leaves, record
that error separately and exclude the ambiguous pass from calibration.
Report excluded and abandoned passes separately when measuring usability.

Put the reports and a plan like this in a private folder. Each label key is a
track ID from its report. Use the class keys from `classifier.DEFAULT_CLASS_NAMES`.
Label every judged track in the pass, even when the server could not confirm it.

```json
[
  {"plant":"p01","split":"calibration","report":"first.json","labels":{"1":"healthy","2":"pests"}},
  {"plant":"p02","split":"audit","report":"second.json","labels":{"1":"healthy"}}
]
```

From `server/`, run `python tools/audit_live_scan.py /path/to/plan.json`.
Keep each plan to one model version and one detector resolution. The tool rejects
identical report contents, incomplete or camera-only passes, passes without a
judged track and plants shared between splits. Use separate plans for 320 px
and 640 px. Keep a plant in the same split across plans. The report's
`model_version` identifies the detector version only. Record the app revision,
detector and Aqua bundle identities, Gamma release and capture conditions
separately. Keep models, thresholds and capture protocol fixed.

The tool counts calibration passes separately. Reserve 300 to 500 labelled
passes for fitting the track temperature on the exported model. The audit
split stays held out. The command only measures the recorded probabilities.

- A confirmed disease that disagrees with the human label counts as a false red.
  A plant with several false reds counts once across all its passes. The rate
  and Wilson 95% interval use only plants with an accepted confirmation.
  Check the denominator against all audit plants, including those with no
  accepted reply. A missing rate means zero eligible plants. Use at least 50
  independently labelled plants for the closed-test safety check.
- The healthy audit compares human labels with up to two randomly ranked
  retained green tracks per pass, subject to spare slots and distinct frames.
  The report marks these audits only after a complete Gamma response,
  even if an individual answer remains unresolved. Divide `healthy_audit_errors`
  by `healthy_audit_tracks` when the count is positive. Phone and server
  agreement compares the phone's top class with accepted server results,
  including the healthy audits. Track counts are descriptive because
  several tracks may come from the same plant.
- For track calibration diagnostics the tool computes negative log likelihood
  from each track's fused phone vector, with probabilities floored at 1e-12.
  It averages first within each physical plant, then across plants.

Set acceptance targets before testing, as described in [the closed-test
design](LIVE_SCAN.md). The report contains no automatic release decision.
