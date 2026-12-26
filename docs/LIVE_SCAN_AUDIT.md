# Auditing live scans and fitting the track temperature

Labelled reports answer two questions about the [live scan](LIVE_SCAN.md): how often a
plant gets a red leaf it should not have, and whether the phone is as sure of a leaf as
it has a right to be. The first is only measured. The second also has a correction, one
number for all phones called the track temperature.

| Step | Where |
|---|---|
| Record and label passes | phones of staff admins, by hand |
| Check the reports, measure errors and loss | `server/tools/audit_live_scan.py` |
| Fit the track temperature | `server/train_notebook.ipynb`, §7b, the last cell |
| Apply it | `PROD_LIVE_TRACK_TEMPERATURE` ([deploy](../deploy/README.md) §8.6) |

The tool never fits anything. Fitting belongs to the notebook, like every other
calibration of this project.

Set acceptance targets before testing, as described in [the closed-test
design](LIVE_SCAN.md). Nothing here makes a release decision.

## 1. Record

- Use Android phones. The iPhone's JSON has another format, which the tool does not
  read.
- Scan as a staff admin. The phone sends the image-free JSON of a completed and saved
  pass to the server by itself, and there it lies as `<pass id>.json` in
  `/data/live_reports` ([deploy](../deploy/README.md) §8.6). The tool reads these files
  as they are. You can also share the JSON from the result page. Wait for the answer
  first: exports from before and after the answer differ, so the same pass would count
  twice, and so would a stored and a shared copy. Keep the files private.
- Keep models, thresholds, app version and capture protocol fixed. The report's
  `model_version` identifies the detector only, so write down the app version, the
  detector and Aqua bundle identities, the Gamma release and the conditions separately.
- Do not change `LIVE_TRACK_TEMPERATURE` while recording. Each report says in
  `track_temperature` which value its phone applied, and **all reports of one plan need
  the same value**. After a change, phones follow with their next detector check, so
  look at that field before starting a new plan.
- Count excluded and abandoned passes too. They matter for usability.

## 2. Label

- Label the physical leaves before scanning, not from what the phone says.
- A label belongs to a track ID of the report, and the camera screen shows no IDs. So
  record passes where one label is right for every leaf in view: a plant whose leaves
  all share one condition, or one leaf held apart from the rest. Give a plant with
  healthy and sick leaves separate passes for each. Leave out a pass where the label of
  any judged track is in doubt, and write down when the tracker switched leaves.
- A track with `"replaced": true` gave its place to a more suspicious leaf and was not
  sent. Its votes still count, so it needs a label too.
- Label every judged track, also when the server could not confirm it. A track in state
  `SCANNING` was not judged by the phone. It needs a label only when the server answered
  for it, so when its `confirmed_class` is set.
- Give each physical plant a short local key that has nothing to do with accounts or
  devices. All passes of a plant stay in one split, also across plans.

## 3. Write the plan

Put the reports and a plan like this in a private folder. The labels are the class keys
of `classifier.DEFAULT_CLASS_NAMES`.

```json
[
  {"plant":"p01","split":"calibration","report":"first.json","labels":{"1":"healthy","2":"healthy"}},
  {"plant":"p02","split":"audit","report":"second.json","labels":{"1":"pests"}}
]
```

- **calibration** plants fit the track temperature. Aim for 300 to 500 passes. The fit
  refuses fewer than 50 plants.
- **audit** plants only judge. Use at least 50 independently labelled ones for the
  closed-test safety check. Fewer than 50 never change the track temperature either, and
  proving its gain can take 100 or more.
- One plan holds one detector version, one detector resolution and one applied track
  temperature. Use separate plans for 320 px (2D) and 640 px (AR).

## 4. Measure

From `server/`, with `requirements-dev.txt` installed:

```bash
python tools/audit_live_scan.py /path/to/plan.json
python tools/audit_live_scan.py /path/to/plan.json --track-temperature 1.6
```

The tool rejects identical reports, unfinished or camera-only passes, passes without a
judged track, plants in both splits, and reports that mix the things above or do not say
which track temperature was applied. Apart from the counts and the loss under
`calibration`, all numbers come from the audit split.

- `incorrect_red_per_confirmed_plant`: a confirmed disease that disagrees with the human
  label is a false red. A plant with several counts once across all its passes. The rate
  and its Wilson 95% interval cover only plants with an accepted confirmation, so
  compare that number with all audit plants. No rate means no eligible plants.
- `healthy_audit_errors` of `healthy_audit_tracks`: leaves that seemed healthy to the
  phone, sent to the server, and a human calls sick. Tapped and suspicious leaves take
  the upload places first, then the rest by risk. On a plant with more than eight
  leaves they are therefore not a random sample. The report marks them only after a
  complete server answer, even if a single leaf stays unresolved.
- `phone_server_agreements` of `phone_judged_confirmed_tracks`: the phone's top class
  equals the accepted server answer. `confirmed_tracks` also counts leaves the phone had
  no opinion on. Several tracks may come from one plant, so track counts only describe.
- `mean_per_plant_track_nll`: the negative log likelihood of the human label under each
  track's fused phone probabilities, as the phone showed them, floored at 1e-12.
  Averaged within each plant first, then over plants. Lower is better, and being sure
  and wrong costs most.
- `track_temperature`, with `--track-temperature VALUE` only: the same loss on both
  splits with the applied temperature (`nll_applied`) and with yours (`nll`). The tool
  undoes the applied one before it tries another, so the numbers do not depend on what
  the server had set.

## 5. Fit the track temperature

A phone fuses up to four views of a leaf that are not fully independent, so its
probabilities can be too sure of themselves. With track temperature T it raises each one
to `1/T` and renormalises. Above 1 softens, below 1 sharpens, 1 changes nothing. The top
class stays the same, but fewer or more leaves reach the phone's own green or need a
closer look, and that decides which photos are sent first. The server's answer for a
photo is not touched.

1. Open `server/train_notebook.ipynb` with Jupyter in a checkout of the repository, on
   any computer. No GPU and no other cell is needed.
2. In the last cell (§7b) set `LIVE_TRACK_PLAN` to the path of the plan and run that
   cell alone. With an empty path it is skipped, so a training run never fits it.
3. It undoes the applied temperature, fits one value between 0.5 and 5 on the
   calibration plants, each with the same weight, and prints the loss before and after
   on both splits. The audit plants never influence the value. Fewer than 50 calibration
   plants stop it. `LIVE_TRACK_ALLOW_SMALL` lets a trial run through, but a trial's
   value is not for the server.
4. Follow its last line. It names a new value only when there are at least 50 audit
   plants, their loss falls and the 95% interval of that change, resampled by plant,
   stays below zero. Otherwise it says why the present value should stay. A fit that
   ends at 0.5 or 5 usually means wrong labels.
5. The server has one value for both detector resolutions. Fit it on the 320 px plan and
   check it on the 640 px plan with `--track-temperature`.
6. Clear the cell's output and the path before saving the notebook.

To apply it, set `PROD_LIVE_TRACK_TEMPERATURE` in the env file and restart the app API
([deploy](../deploy/README.md) §8.6). Then record a few new passes: their
`track_temperature` must show the new value, and they belong in a new plan. Fitting such
a plan later gives the full value again, not a correction on top of the old one.
