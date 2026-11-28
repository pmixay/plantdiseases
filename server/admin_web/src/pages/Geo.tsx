import { useMemo, useState } from "react";
import { EyeOff, Globe, MapPin, MapPinOff, Trophy } from "lucide-react";
import * as metrics from "../api/metrics";
import type { GeoCountry, GeoRegion, GeoReply } from "../api/types";
import { BarList, StatTile, WorldMap, type MapValue } from "../charts";
import { count, countryName, isCountryCode, percent, rate } from "../lib/format";
import { useRange } from "../lib/range";
import { useLoad } from "../lib/useLoad";
import { HiddenCount, Segmented } from "../ui/controls";
import { Card, EmptyState, Load } from "../ui/layout";
import { MetricsHeader, sum } from "./metricsShared";

type Metric = "active" | "installs" | "scans";
const METRICS: readonly Metric[] = ["active", "installs", "scans"];
const METRIC_LABEL: Record<Metric, string> = { active: "Active users", installs: "Installs", scans: "Scans" };
const FALLBACK_ATTRIBUTION = "This product includes GeoLite2 data created by MaxMind, available from https://www.maxmind.com";

export function GeoPage() {
  const [days, range, setRange] = useRange();
  const [metric, setMetric] = useState<Metric>("active");
  const state = useLoad(() => metrics.geo(days), [days]);
  return (
    <>
      <MetricsHeader
        title="Geo"
        subtitle="Approximate country and region, looked up offline from the request address. The address is never stored."
        range={range}
        onRange={setRange}
        loading={state.loading}
        onRefresh={state.reload}
      />
      <Load state={state}>{(data) => <GeoBody data={data} metric={metric} onMetric={setMetric} />}</Load>
    </>
  );
}

function valueOf(row: GeoCountry | GeoRegion, metric: Metric): number | null {
  return row[metric];
}

function hiddenOf(row: GeoCountry | GeoRegion, metric: Metric): boolean {
  return row[metric] === null;
}

function Cell({ row, metric }: { row: GeoCountry | GeoRegion; metric: Metric }) {
  return hiddenOf(row, metric) ? <HiddenCount side="left" /> : <>{count(valueOf(row, metric))}</>;
}

function GeoBody({ data, metric, onMetric }: { data: GeoReply; metric: Metric; onMetric: (metric: Metric) => void }) {
  const known = useMemo(() => data.countries.filter((c) => isCountryCode(c.country)), [data.countries]);
  const ranked = useMemo(
    () => [...known].sort((a, b) => (valueOf(b, metric) ?? -1) - (valueOf(a, metric) ?? -1) || countryName(a.country).localeCompare(countryName(b.country))),
    [known, metric],
  );
  const top = ranked.find((c) => valueOf(c, metric) !== null);
  const [picked, setPicked] = useState<string | null>(null);
  const selected = picked && known.some((c) => c.country.toUpperCase() === picked) ? picked : (top?.country.toUpperCase() ?? null);

  if (!data.available) {
    return (
      <div className="stack">
        <EmptyState
          icon={MapPinOff}
          title="Geo lookup is not set up"
          text="The server has no readable GeoIP database (GEOIP_DB_PATH), so every request counts as an unknown location. The Status page shows the component."
        />
        <Attribution text={data.attribution} />
      </div>
    );
  }

  const values: Record<string, MapValue> = {};
  for (const row of known) values[row.country.toUpperCase()] = { value: valueOf(row, metric), hidden: hiddenOf(row, metric) };
  const visibleTotal = sum(known.map((c) => valueOf(c, metric) ?? 0));
  const hiddenCountries = known.filter((c) => hiddenOf(c, metric)).length;
  const regions = data.regions
    .filter((r) => r.country.toUpperCase() === selected)
    .sort((a, b) => (valueOf(b, metric) ?? -1) - (valueOf(a, metric) ?? -1));

  return (
    <div className="stack">
      <div className="tiles">
        <StatTile accent icon={Globe} label="Countries" value={count(known.length)} hint={`${count(sum(known.map((c) => c.active ?? 0)))} active users placed`} />
        <StatTile icon={Trophy} label={`Top country, ${METRIC_LABEL[metric].toLowerCase()}`} value={top ? countryName(top.country) : "-"} hint={top ? `${count(valueOf(top, metric))}, ${percent(valueOf(top, metric) ?? 0, visibleTotal)}` : undefined} />
        <StatTile icon={MapPinOff} label="Unknown location" value={rate(data.unknown_share)} hint="Of requests, no country found" />
        <StatTile icon={EyeOff} label="Shown as under 5" value={count(hiddenCountries)} hint="Countries with a count under 5" />
      </div>

      <Card
        title={`${METRIC_LABEL[metric]} by country`}
        icon={Globe}
        actions={<Segmented<Metric> value={metric} options={METRICS} onChange={onMetric} labelOf={(m) => METRIC_LABEL[m]} label="Metric" />}
      >
        <div className="geo-map-row">
          <div className="geo-map">
            <WorldMap
              values={values}
              metricLabel={METRIC_LABEL[metric]}
              nameOf={countryName}
              selected={selected}
              onPick={setPicked}
              ariaLabel={`${METRIC_LABEL[metric]} by country, world map`}
            />
            <p className="geo-unknown">
              <MapPinOff size={15} aria-hidden="true" />
              <span>
                Unknown location: <b>{rate(data.unknown_share)}</b> of requests. Not on the map or in the shares. Countries too small for the map are in the ranking.
              </span>
            </p>
            <Attribution text={data.attribution} />
          </div>
          <div className="geo-side">
            <h3 className="sub-title">Top countries</h3>
            <BarList
              rows={ranked.map((c) => ({ label: countryName(c.country), value: valueOf(c, metric) ?? 0, hidden: hiddenOf(c, metric) }))}
              limit={12}
              ariaLabel={`${METRIC_LABEL[metric]} by country`}
              onPick={(row) => {
                const hit = known.find((c) => countryName(c.country) === row.label);
                if (hit) setPicked(hit.country.toUpperCase());
              }}
            />
          </div>
        </div>
      </Card>

      <div className="grid-2">
        <Card title="Country ranking" icon={Trophy} className="card-flush">
          <div className="table-wrap table-plain table-scroll">
            <table className="table table-pick">
              <thead>
                <tr>
                  <th>Country</th>
                  <th className="num">Active</th>
                  <th className="num">Installs</th>
                  <th className="num">Scans</th>
                  <th className="num">Share</th>
                </tr>
              </thead>
              <tbody>
                {ranked.map((c) => {
                  const code = c.country.toUpperCase();
                  return (
                    <tr
                      key={code}
                      tabIndex={0}
                      className={code === selected ? "row-selected" : undefined}
                      aria-selected={code === selected}
                      onClick={() => setPicked(code)}
                      onKeyDown={(event) => event.key === "Enter" && setPicked(code)}
                    >
                      <td>
                        <b>{countryName(c.country)}</b>
                      </td>
                      <td className="num">
                        <Cell row={c} metric="active" />
                      </td>
                      <td className="num">
                        <Cell row={c} metric="installs" />
                      </td>
                      <td className="num">
                        <Cell row={c} metric="scans" />
                      </td>
                      <td className="num">{c.share === null ? <HiddenCount side="left" /> : rate(c.share)}</td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
        </Card>
        <Card title={selected ? `Regions in ${countryName(selected)}` : "Regions"} icon={MapPin} className="card-flush">
          {regions.length ? (
            <div className="table-wrap table-plain table-scroll">
              <table className="table">
                <thead>
                  <tr>
                    <th>Region</th>
                    <th className="num">Active</th>
                    <th className="num">Installs</th>
                    <th className="num">Scans</th>
                  </tr>
                </thead>
                <tbody>
                  {regions.map((r) => (
                    <tr key={r.region || "unknown"}>
                      <td>
                        <b>{r.region || "Unknown region"}</b>
                      </td>
                      <td className="num">
                        <Cell row={r} metric="active" />
                      </td>
                      <td className="num">
                        <Cell row={r} metric="installs" />
                      </td>
                      <td className="num">
                        <Cell row={r} metric="scans" />
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          ) : (
            <p className="plain pad">{selected ? "No region has a count to show for this country." : "Pick a country on the map or in the ranking."}</p>
          )}
        </Card>
      </div>
    </div>
  );
}

/** The GeoIP data licence (MaxMind GeoLite2 EULA) asks for this notice wherever
 *  the data shows. The server sends the exact text; its https link is made live. */
function Attribution({ text }: { text?: string | null }) {
  const notice = text?.trim() || FALLBACK_ATTRIBUTION;
  const match = /https:\/\/[^\s,;)]+/.exec(notice);
  if (!match) return <p className="attribution">{notice}</p>;
  const url = match[0].replace(/[.]$/, "");
  const at = notice.indexOf(url);
  return (
    <p className="attribution">
      {notice.slice(0, at)}
      <a href={url} target="_blank" rel="noopener noreferrer">
        {url.replace(/^https:\/\//, "")}
      </a>
      {notice.slice(at + url.length)}
    </p>
  );
}
