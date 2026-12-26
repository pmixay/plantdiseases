import { Flower2, Gauge, Globe, Layers, Leaf, ListOrdered, Smartphone, Sprout } from "lucide-react";
import * as metrics from "../api/metrics";
import type { DiseasesReply } from "../api/types";
import { BarList, Legend, ORDINAL, ShareBars, StackedBars, StatTile, TONES8, type Series } from "../charts";
import { count, countryName, dayLabel, percent, rate } from "../lib/format";
import { useRange } from "../lib/range";
import { useLoad } from "../lib/useLoad";
import { HiddenCount } from "../ui/controls";
import { Card, EmptyState, Load } from "../ui/layout";
import { confidenceLabel, CONFIDENCE_ORDER, inOrder, MetricsHeader, nameOf, sum } from "./metricsShared";

const NOT_DISEASE = new Set(["healthy", "not_a_plant"]);
const WHERE: Series[] = [
  { key: "server", label: "Server", tone: "s1" },
  { key: "aqua", label: "Aqua on device", tone: "s3" },
];
const TOP_CLASSES = 8;
const FAMILIES: Record<string, string> = { aqua: "Aqua on device", gamma: "Gamma, server", frontier: "Frontier, server" };

export function DiseasesPage() {
  const [days, range, setRange] = useRange();
  const state = useLoad(() => metrics.diseases(days), [days]);
  return (
    <>
      <MetricsHeader
        title="Diseases"
        subtitle="What the model found, on the server and on device."
        range={range}
        onRange={setRange}
        loading={state.loading}
        onRefresh={state.reload}
      />
      <Load state={state}>{(data) => <DiseasesBody data={data} />}</Load>
    </>
  );
}

function DiseasesBody({ data }: { data: DiseasesReply }) {
  const ranked = [...data.classes].sort((a, b) => b.total - a.total);
  const total = sum(ranked.map((c) => c.total));
  if (!total) return <EmptyState icon={Leaf} title="No diagnoses in this range" text="Nothing has been counted yet." />;
  const aqua = sum(ranked.map((c) => c.aqua));
  const diseases = ranked.filter((c) => !NOT_DISEASE.has(c.class));
  const healthy = ranked.find((c) => c.class === "healthy");
  const max = Math.max(1, ...ranked.map((c) => c.total));
  const top = ranked.slice(0, TOP_CLASSES).map((c) => c.class);
  // Colour follows the class: the same class keeps its colour across days.
  const series: Series[] = [
    ...top.map((name, index) => ({ key: name, label: nameOf(name), tone: TONES8[index] ?? "muted" })),
    ...(ranked.length > TOP_CLASSES ? [{ key: "__other", label: "Other", tone: "muted" as const }] : []),
  ];
  const byDay = data.by_day.map((d) => {
    const values: Record<string, number> = {};
    for (const [name, n] of Object.entries(d.classes)) {
      const key = top.includes(name) ? name : "__other";
      values[key] = (values[key] ?? 0) + n;
    }
    return { label: dayLabel(d.day), values };
  });
  const buckets: Series[] = CONFIDENCE_ORDER.map((bucket, index) => ({ key: bucket, label: confidenceLabel(bucket), tone: ORDINAL[index] ?? "o5" }));
  const confidence = inOrder(data.confidence_by_class, ranked.map((c) => c.class), (r) => r.class).slice(0, 10);
  return (
    <div className="stack">
      <div className="tiles">
        <StatTile accent icon={Leaf} label="Results" value={count(total)} hint={`${ranked.length} classes seen`} spark={data.by_day.map((d) => sum(Object.values(d.classes)))} />
        <StatTile icon={Flower2} label="Top disease" value={diseases[0] ? nameOf(diseases[0].class) : "-"} hint={diseases[0] ? `${count(diseases[0].total)}, ${percent(diseases[0].total, total)} of results` : undefined} />
        <StatTile icon={Sprout} label="Healthy" value={percent(healthy?.total ?? 0, total)} hint={`${count(healthy?.total ?? 0)} results`} />
        <StatTile icon={Smartphone} label="On device" value={percent(aqua, total)} hint={`${count(aqua)} Aqua results`} />
      </div>

      <Card title="Class ranking" icon={ListOrdered} className="card-flush" actions={<Legend series={WHERE} />}>
        <div className="table-wrap table-plain">
          <table className="table">
            <thead>
              <tr>
                <th className="num">#</th>
                <th>Class</th>
                <th className="num">Server</th>
                <th className="num">Aqua</th>
                <th className="num">Total</th>
                <th className="rank-col">Share</th>
              </tr>
            </thead>
            <tbody>
              {ranked.map((c, index) => (
                <tr key={c.class}>
                  <td className="num">{index + 1}</td>
                  <td>
                    <b>{nameOf(c.class)}</b>
                  </td>
                  <td className="num">{count(c.server)}</td>
                  <td className="num">{count(c.aqua)}</td>
                  <td className="num">
                    <b>{count(c.total)}</b>
                  </td>
                  <td className="rank-col">
                    <span className="rank-bar" aria-label={`${nameOf(c.class)}: ${rate(c.share)} of results`}>
                      <span className="rank-track">
                        {c.server > 0 ? <span className="rank-seg swatch-s1" style={{ width: `${(c.server / max) * 100}%` }} /> : null}
                        {c.aqua > 0 ? <span className="rank-seg swatch-s3" style={{ width: `${(c.aqua / max) * 100}%` }} /> : null}
                      </span>
                      <b>{rate(c.share)}</b>
                    </span>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </Card>

      <Card title="Classes per day" icon={Leaf}>
        <StackedBars data={byDay} series={series} height={260} ariaLabel="Results per day by class, top eight and other" />
      </Card>

      <div className="grid-2">
        <Card title="Confidence by class" icon={Gauge}>
          <ShareBars
            rows={confidence.map((r) => ({ label: nameOf(r.class), values: r.buckets }))}
            series={buckets}
            ariaLabel="Diagnosed scans per class by confidence bucket"
          />
        </Card>
        <Card title="Top species and disease" icon={Flower2} className="card-flush">
          {data.top_species.length ? (
            <div className="table-wrap table-plain">
              <table className="table">
                <thead>
                  <tr>
                    <th>Species</th>
                    <th>Class</th>
                    <th className="num">Results</th>
                  </tr>
                </thead>
                <tbody>
                  {[...data.top_species]
                    .sort((a, b) => b.n - a.n)
                    .slice(0, 9)
                    .map((row) => (
                      <tr key={row.species + row.class}>
                        <td>
                          <i>{row.species}</i>
                        </td>
                        <td>{nameOf(row.class)}</td>
                        <td className="num">
                          <b>{count(row.n)}</b>
                        </td>
                      </tr>
                    ))}
                </tbody>
              </table>
            </div>
          ) : (
            <p className="plain pad">No species were resolved in this range.</p>
          )}
        </Card>
      </div>

      <Card title="By model family" icon={Layers}>
        <div className={`family-grid family-${Math.min(3, data.by_family.length)}`}>
          {data.by_family.map((family) => (
            <div key={family.family}>
              <h3 className="sub-title">{FAMILIES[family.family] ?? nameOf(family.family)}</h3>
              <BarList rows={Object.entries(family.classes).map(([name, n]) => ({ label: nameOf(name), value: n }))} limit={6} tone={family.family === "aqua" ? "s3" : "s1"} ariaLabel={`Results by class, ${family.family}`} />
            </div>
          ))}
        </div>
      </Card>

      <Card title="Top classes by country" icon={Globe} className="card-flush">
        {data.by_country.length ? (
          <div className="table-wrap table-plain">
            <table className="table">
              <thead>
                <tr>
                  <th>Country</th>
                  <th>First</th>
                  <th>Second</th>
                  <th>Third</th>
                </tr>
              </thead>
              <tbody>
                {data.by_country.map((row) => (
                  <tr key={row.country}>
                    <td>
                      <b>{countryName(row.country)}</b>
                    </td>
                    {[0, 1, 2].map((index) => {
                      const cell = row.top[index];
                      return (
                        <td key={index}>
                          {cell ? (
                            <span className="cell-row">
                              {nameOf(cell.class)}
                              {cell.hidden || cell.n === null ? <HiddenCount side="left" /> : <b>{count(cell.n)}</b>}
                            </span>
                          ) : (
                            "-"
                          )}
                        </td>
                      );
                    })}
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        ) : (
          <p className="plain pad">No country has enough results to show.</p>
        )}
      </Card>
    </div>
  );
}
