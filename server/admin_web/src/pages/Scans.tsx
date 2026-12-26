import { CircleSlash, Clock, Database, Gauge, Layers, Leaf, ScanLine, Search, Smartphone, Sprout, Target, Users } from "lucide-react";
import * as metrics from "../api/metrics";
import type { ScansReply } from "../api/types";
import { BarChart, BarList, Donut, StackedBars, StatTile, type Series } from "../charts";
import { count, dayLabel, percent, rate } from "../lib/format";
import { useRange } from "../lib/range";
import { useLoad } from "../lib/useLoad";
import { Card, EmptyState, Load } from "../ui/layout";
import { bars, confidenceLabel, CONFIDENCE_ORDER, inOrder, LATENCY_ORDER, MetricsHeader, nameOf, SIZE_ORDER, sum } from "./metricsShared";

const WHERE: Series[] = [
  { key: "server", label: "Server", tone: "s1" },
  { key: "aqua", label: "Aqua on device", tone: "s3" },
];
const OUTCOME: Series[] = [
  { key: "diagnosed", label: "Diagnosed", tone: "s1" },
  { key: "abstained", label: "Abstained", tone: "s4" },
  { key: "failed", label: "Failed", tone: "bad" },
];
const CALLERS: Record<string, string> = { guest: "Guest", account: "Signed in", api_key: "API key" };
const REASONS: Record<string, string> = {
  image_quality: "Image quality",
  nap_ood_gated: "Unfamiliar image",
  not_a_plant: "Not a plant",
  low_confidence: "Low confidence",
};

export function ScansPage() {
  const [days, range, setRange] = useRange();
  const state = useLoad(() => metrics.scans(days), [days]);
  return (
    <>
      <MetricsHeader
        title="Scans"
        subtitle="Every diagnosis request, on the server and on device, and plant identification."
        range={range}
        onRange={setRange}
        loading={state.loading}
        onRefresh={state.reload}
      />
      <Load state={state}>{(data) => <ScansBody data={data} />}</Load>
    </>
  );
}

function ScansBody({ data }: { data: ScansReply }) {
  const server = sum(data.by_day.map((d) => d.server));
  const aqua = sum(data.by_day.map((d) => d.aqua));
  const diagnosed = sum(data.by_day.map((d) => d.diagnosed));
  const abstained = sum(data.by_day.map((d) => d.abstained));
  const failed = sum(data.by_day.map((d) => d.failed));
  const outcomes = diagnosed + abstained + failed;
  const identify = sum(data.identify.by_day.map((d) => d.n));
  if (!server && !aqua && !identify) {
    return <EmptyState icon={ScanLine} title="No scans in this range" text="Nothing has been counted yet." />;
  }
  return (
    <div className="stack">
      <div className="tiles tiles-3">
        <StatTile accent icon={ScanLine} label="Server scans" value={count(server)} hint={`${percent(server, server + aqua)} of all scans`} spark={data.by_day.map((d) => d.server)} />
        <StatTile icon={Smartphone} label="Aqua scans" value={count(aqua)} hint="Counted the day after" spark={data.by_day.slice(0, -1).map((d) => d.aqua)} sparkTone="s3" />
        <StatTile icon={Target} label="Diagnosed" value={percent(diagnosed, outcomes)} hint={`${count(diagnosed)} scans`} />
        <StatTile icon={CircleSlash} label="Abstained" value={percent(abstained, outcomes)} hint={`${count(abstained)} scans`} />
        <StatTile icon={Database} label="Cache hits" value={rate(data.cache_hit_rate)} hint="Same photo sent again" />
        <StatTile icon={Sprout} label="Species resolved" value={rate(data.species_resolved_rate)} hint="Of diagnosed scans" />
      </div>

      <div className="grid-2">
        <Card title="Server and Aqua per day" icon={ScanLine}>
          <StackedBars data={data.by_day.map((d) => ({ label: dayLabel(d.day), values: { server: d.server, aqua: d.aqua } }))} series={WHERE} height={230} ariaLabel="Scans per day on the server and on device" />
        </Card>
        <Card title="Outcomes per day" icon={Target}>
          <StackedBars
            data={data.by_day.map((d) => ({ label: dayLabel(d.day), values: { diagnosed: d.diagnosed, abstained: d.abstained, failed: d.failed } }))}
            series={OUTCOME}
            height={230}
            ariaLabel="Scans per day by outcome"
          />
        </Card>
      </div>

      <div className="grid-3">
        <Card title="Outcomes" icon={Target}>
          <BarList rows={bars(data.outcomes, (r) => nameOf(r.outcome), (r) => r.n)} ariaLabel="Server scans by outcome" />
        </Card>
        <Card title="Why it abstained" icon={CircleSlash}>
          <BarList rows={bars(data.abstention_reasons, (r) => REASONS[r.reason] ?? nameOf(r.reason), (r) => r.n)} tone="s4" ariaLabel="Abstentions by reason" />
        </Card>
        <Card title="Who asked" icon={Users}>
          <Donut slices={bars(data.callers, (r) => CALLERS[r.caller] ?? nameOf(r.caller), (r) => r.n)} ariaLabel="Server scans by caller" centerLabel="scans" />
        </Card>
        <Card title="Model family served" icon={Layers}>
          <Donut slices={bars(data.families, (r) => nameOf(r.family), (r) => r.n)} ariaLabel="Server scans by served model family" centerLabel="scans" />
        </Card>
        <Card title="Family fallbacks" icon={Layers}>
          <BarList rows={bars(data.fallbacks, (r) => nameOf(r.reason), (r) => r.n)} tone="s2" ariaLabel="Requests served by another family, by reason" />
        </Card>
        <Card title="App version" icon={Smartphone}>
          <BarList rows={bars(data.versions, (r) => (r.app_version && r.app_version !== "unknown" ? r.app_version : "Unknown"), (r) => r.n)} tone="s2" ariaLabel="Server scans by app version" />
        </Card>
      </div>

      <div className="grid-3">
        <Card title="Confidence" icon={Gauge}>
          <BarChart data={inOrder(data.confidence, CONFIDENCE_ORDER, (r) => r.bucket).map((r) => ({ label: confidenceLabel(r.bucket), value: r.n }))} label="Diagnosed scans" tone="s1" height={200} ariaLabel="Diagnosed scans by confidence" />
        </Card>
        <Card title="Latency" icon={Clock}>
          <BarChart data={inOrder(data.latency, LATENCY_ORDER, (r) => r.bucket).map((r) => ({ label: r.bucket, value: r.n }))} label="Scans" tone="s2" height={200} ariaLabel="Server scans by latency" />
        </Card>
        <Card title="Conformal set size" icon={Leaf}>
          <BarChart
            data={inOrder(data.conformal_sizes, SIZE_ORDER, (r) => String(r.size)).map((r) => ({ label: `${r.size} ${String(r.size) === "1" ? "class" : "classes"}`, value: r.n }))}
            label="Scans"
            tone="s4"
            height={200}
            ariaLabel="Diagnosed scans by conformal set size"
          />
        </Card>
      </div>

      <Identify data={data} total={identify} />
    </div>
  );
}

function Identify({ data, total }: { data: ScansReply; total: number }) {
  return (
    <section className="band">
      <h2 className="section-title">
        <Search size={16} aria-hidden="true" /> Plant identification
        <span className="section-count">{count(total)} requests</span>
      </h2>
      <div className="grid-wide">
        <Card title="Requests per day" icon={Search}>
          <BarChart data={data.identify.by_day.map((d) => ({ label: dayLabel(d.day), value: d.n }))} label="Identifications" tone="s2" height={220} ariaLabel="Plant identification requests per day" />
        </Card>
        <Card title="Outcomes" icon={Target}>
          <BarList rows={bars(data.identify.outcomes, (r) => nameOf(r.outcome), (r) => r.n)} tone="s2" ariaLabel="Identification requests by outcome" />
          <h3 className="sub-title">Organ photographed</h3>
          <BarList rows={bars(data.identify.organs, (r) => nameOf(r.organ), (r) => r.n)} tone="s3" ariaLabel="Identification requests by organ" />
        </Card>
      </div>
    </section>
  );
}
