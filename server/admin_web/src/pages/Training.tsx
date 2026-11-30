import { CircleOff, Database, Images, ThumbsDown, ThumbsUp, CircleHelp, Radio } from "lucide-react";
import { useState } from "react";
import * as ops from "../api/ops";
import type { TrainingReply } from "../api/types";
import { BarList, Donut, StackedBars, StatTile, type Series } from "../charts";
import { count, dayLabel, orUnknown, percent, words } from "../lib/format";
import { useLoad } from "../lib/useLoad";
import { Select } from "../ui/controls";
import { Card, Chip, Load, PageHeader, Refresh } from "../ui/layout";

const RANGES = ["7", "30", "90"] as const;
const BY_DAY: Series[] = [
  { key: "consented_scan", label: "Consented scans", tone: "s1" },
  { key: "feedback_upload", label: "Feedback uploads", tone: "s2" },
];
const RECEIPTS: (keyof TrainingReply["receipts"])[] = ["pending", "available", "no_sample", "updated", "consumed"];

export function TrainingPage() {
  const [days, setDays] = useState<(typeof RANGES)[number]>("30");
  const state = useLoad(() => ops.training(Number(days)), [days]);
  return (
    <>
      <PageHeader title="Training data" subtitle="Consented, de-identified samples kept for retraining.">
        <Select value={days} options={RANGES} onChange={setDays} labelOf={(value) => `Last ${value} days`} ariaLabel="Range" />
        <Refresh loading={state.loading} onClick={state.reload} />
      </PageHeader>
      <Load state={state}>{(data) => <TrainingBody data={data} />}</Load>
    </>
  );
}

function named<T>(rows: T[], labelOf: (row: T) => string | null, valueOf: (row: T) => number) {
  return rows.map((row) => ({ label: words(orUnknown(labelOf(row))), value: valueOf(row) }));
}

function TrainingBody({ data }: { data: TrainingReply }) {
  const feedback = data.feedback;
  const judged = feedback.correct + feedback.incorrect + feedback.out_of_head;
  const daily = data.by_day.map((item) => item.consented_scan + item.feedback_upload);
  return (
    <div className="stack">
      {data.capture_enabled ? null : (
        <section className="banner banner-degraded">
          <CircleOff size={34} aria-hidden="true" />
          <div className="banner-text">
            <h2>Capture is off</h2>
            <p>No new samples are being kept. The numbers below describe what is already stored.</p>
          </div>
        </section>
      )}
      <div className="chips">
        <Chip tone={data.capture_enabled ? "green" : "bad"} icon={data.capture_enabled ? Radio : CircleOff}>
          Capture {data.capture_enabled ? "on" : "off"}
        </Chip>
        <Chip>Consent version: {data.consent_version ?? "none"}</Chip>
        <Chip>Retention: {data.retention_days === null ? "no limit" : `${count(data.retention_days)} days`}</Chip>
        <Chip>Image cap: {count(data.max_images)}</Chip>
        <Chip>Healthy keep rate: {data.healthy_keep_rate === null ? "-" : `${Math.round(data.healthy_keep_rate * 100)}%`}</Chip>
        <Chip>Daily cap per class: {count(data.daily_cap_per_class)}</Chip>
      </div>
      <div className="tiles tiles-5">
        <StatTile accent icon={Database} label="Samples" value={count(data.totals.samples)} spark={daily} />
        <StatTile
          icon={Images}
          label="Images"
          value={count(data.totals.images)}
          hint={data.max_images ? `${percent(data.totals.images, data.max_images)} of the cap` : undefined}
        />
        <StatTile icon={ThumbsUp} label="Confirmed correct" value={count(feedback.correct)} hint={judged ? `${percent(feedback.correct, judged)} of feedback` : undefined} />
        <StatTile icon={ThumbsDown} label="Corrected" value={count(feedback.incorrect)} hint={judged ? `${percent(feedback.incorrect, judged)} of feedback` : undefined} />
        <StatTile icon={CircleHelp} label="Outside the class list" value={count(feedback.out_of_head)} hint={judged ? `${percent(feedback.out_of_head, judged)} of feedback` : undefined} />
      </div>
      <Card title="Samples per day">
        <StackedBars
          data={data.by_day.map((item) => ({
            label: dayLabel(item.day),
            values: { consented_scan: item.consented_scan, feedback_upload: item.feedback_upload },
          }))}
          series={BY_DAY}
          ariaLabel="Samples kept per day, by source"
        />
      </Card>
      <div className="grid-2">
        <Card title="Predicted class">
          <BarList rows={named(data.by_class, (r) => r.predicted_class, (r) => r.n)} limit={12} ariaLabel="Samples by predicted class" />
        </Card>
        <Card title="Corrections" className="card-flush">
          {feedback.corrections.length ? (
            <div className="table-wrap table-plain">
              <table className="table">
                <thead>
                  <tr>
                    <th>Model said</th>
                    <th>Member corrected to</th>
                    <th className="num">Samples</th>
                  </tr>
                </thead>
                <tbody>
                  {[...feedback.corrections]
                    .sort((a, b) => b.n - a.n)
                    .slice(0, 12)
                    .map((item, index) => (
                      <tr key={index}>
                        <td>{words(orUnknown(item.predicted_class))}</td>
                        <td>
                          <b>{words(orUnknown(item.corrected_class))}</b>
                        </td>
                        <td className="num">{count(item.n)}</td>
                      </tr>
                    ))}
                </tbody>
              </table>
            </div>
          ) : (
            <p className="plain pad">No corrections in this range.</p>
          )}
        </Card>
      </div>
      <div className="grid-3">
        <Card title="Model family">
          <Donut slices={named(data.by_family, (r) => r.model_family, (r) => r.n)} ariaLabel="Samples by model family" centerLabel="samples" />
        </Card>
        <Card title="Model version">
          <BarList rows={data.by_model_version.map((r) => ({ label: orUnknown(r.model_version), value: r.n }))} tone="s2" ariaLabel="Samples by model version" />
        </Card>
        <Card title="Source">
          <Donut slices={named(data.totals.by_source, (r) => r.source, (r) => r.n)} ariaLabel="Samples by source" centerLabel="samples" />
        </Card>
      </div>
      <div className="grid-3">
        <Card title="Review status">
          <BarList rows={named(data.totals.by_review_status, (r) => r.status, (r) => r.n)} ariaLabel="Samples by review status" />
        </Card>
        <Card title="Export status">
          <BarList rows={named(data.totals.by_export_status, (r) => r.status, (r) => r.n)} tone="s2" ariaLabel="Samples by export status" />
        </Card>
        <Card title="Consent receipts">
          <BarList ordered rows={RECEIPTS.map((key) => ({ label: words(key), value: data.receipts[key] ?? 0 }))} tone="s3" ariaLabel="Consent receipts by state" />
        </Card>
      </div>
      <div className="grid-2">
        <Card title="Sharpness">
          <BarList ordered rows={named(data.by_blur, (r) => r.bucket, (r) => r.n)} tone="s4" ariaLabel="Samples by blur bucket" />
        </Card>
        <Card title="Severity">
          <BarList ordered rows={named(data.by_severity, (r) => r.severity, (r) => r.n)} tone="s5" ariaLabel="Samples by severity" />
        </Card>
      </div>
    </div>
  );
}
