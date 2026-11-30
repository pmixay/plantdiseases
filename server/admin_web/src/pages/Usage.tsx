import { CalendarDays, Download, Languages, Repeat, Smartphone, UserCheck, UserPlus, Users, UsersRound } from "lucide-react";
import * as metrics from "../api/metrics";
import type { UsageReply } from "../api/types";
import { BarChart, BarList, Donut, LineArea, ShareArea, StackedBars, StatTile, TONES, type Series } from "../charts";
import { count, dayLabel, periodLabel, rate } from "../lib/format";
import { useRange } from "../lib/range";
import { useLoad } from "../lib/useLoad";
import { Card, EmptyState, Load, Meter } from "../ui/layout";
import { bars, inOrder, last, MetricsHeader, OPENS_ORDER, sum } from "./metricsShared";

const ACTIVE: Series[] = [
  { key: "guests", label: "Guests", tone: "s1" },
  { key: "accounts", label: "Signed in", tone: "s2" },
];
const LOCALES: Record<string, string> = { en: "English", ru: "Russian", other: "Other" };
const TOP_VERSIONS = 4;

export function UsagePage() {
  const [days, range, setRange] = useRange();
  const state = useLoad(() => metrics.usage(days), [days]);
  return (
    <>
      <MetricsHeader
        title="Usage"
        subtitle="Anonymous daily totals from the app's once-a-day report. No per-user data."
        range={range}
        onRange={setRange}
        loading={state.loading}
        onRefresh={state.reload}
      />
      <Load state={state}>{(data) => <UsageBody data={data} />}</Load>
    </>
  );
}

function UsageBody({ data }: { data: UsageReply }) {
  const today = last(data.by_day);
  const wau = last(data.wau);
  const mau = last(data.mau);
  const installs = sum(data.by_day.map((d) => d.installs));
  const signups = sum(data.signups_by_day.map((d) => d.n));
  const labels = data.by_day.map((d) => dayLabel(d.day));
  if (!data.by_day.some((d) => d.active > 0 || d.installs > 0)) {
    return <EmptyState icon={Users} title="No reports in this range" text="Nothing has been counted yet. The first numbers appear after the app sends its daily report." />;
  }
  return (
    <div className="stack">
      <div className="tiles">
        <StatTile accent icon={Users} label="Active today" value={count(today?.active)} hint={`${rate(today?.account_share)} signed in`} spark={data.by_day.map((d) => d.active)} />
        <StatTile icon={CalendarDays} label="Weekly active" value={count(wau?.active)} hint={mau ? `Monthly ${count(mau.active)}` : undefined} spark={data.wau.map((w) => w.active)} />
        <StatTile icon={Download} label="Installs" value={count(installs)} hint={`${count(today?.installs)} today`} spark={data.by_day.map((d) => d.installs)} sparkTone="s3" />
        <StatTile icon={UserPlus} label="New accounts" value={count(signups)} hint={`${count(last(data.signups_by_day)?.n)} today`} spark={data.signups_by_day.map((d) => d.n)} sparkTone="s2" />
      </div>

      <Card title="Active users per day" icon={Users}>
        <StackedBars
          data={data.by_day.map((d) => ({ label: dayLabel(d.day), values: { guests: d.guests, accounts: d.accounts } }))}
          series={ACTIVE}
          height={240}
          ariaLabel="Active users per day, guests and signed in"
        />
        <h3 className="sub-title">Signed-in share</h3>
        <LineArea
          labels={labels}
          series={[{ key: "share", label: "Signed in", tone: "s2", area: true, values: data.by_day.map((d) => d.account_share) }]}
          height={120}
          top={1}
          format={rate}
          ariaLabel="Share of active users who are signed in, per day"
        />
      </Card>

      <div className="grid-2">
        <Card title="Weekly active users" icon={CalendarDays}>
          <LineArea labels={data.wau.map((w) => periodLabel(w.week))} series={[{ key: "wau", label: "Weekly active", tone: "s1", area: true, values: data.wau.map((w) => w.active) }]} height={200} ariaLabel="Weekly active users" />
        </Card>
        <Card title="Monthly active users" icon={CalendarDays}>
          <LineArea labels={data.mau.map((m) => periodLabel(m.month))} series={[{ key: "mau", label: "Monthly active", tone: "s2", area: true, values: data.mau.map((m) => m.active) }]} height={200} ariaLabel="Monthly active users" />
        </Card>
      </div>

      <div className="grid-2">
        <Card title="Installs per day" icon={Download}>
          <BarChart data={data.by_day.map((d) => ({ label: dayLabel(d.day), value: d.installs }))} label="Installs" tone="s3" height={220} ariaLabel="New installs per day" />
        </Card>
        <Card title="Installs by version" icon={Download}>
          <BarList rows={bars(data.installs_by_version, (r) => r.app_version, (r) => r.n)} tone="s3" ariaLabel="Installs by app version" />
        </Card>
      </div>

      <Versions data={data} />

      <Card title="Active accounts" icon={UsersRound}>
        <div className="figure-row">
          <Figure label="Today" value={count(data.accounts_active.d1)} />
          <Figure label="Last 7 days" value={count(data.accounts_active.d7)} />
          <Figure label="Last 30 days" value={count(data.accounts_active.d30)} />
        </div>
        <LineArea
          labels={data.accounts_active.history.map((h) => dayLabel(h.day))}
          series={[
            { key: "d30", label: "Active in 30 days", tone: "s2", values: data.accounts_active.history.map((h) => h.d30) },
            { key: "d7", label: "Active in 7 days", tone: "s1", values: data.accounts_active.history.map((h) => h.d7) },
            { key: "d1", label: "Active that day", tone: "s3", values: data.accounts_active.history.map((h) => h.d1) },
          ]}
          height={220}
          ariaLabel="Accounts with a session used in the last 1, 7 and 30 days"
        />
      </Card>

      <div className="grid-2">
        <Card title="New accounts per day" icon={UserPlus}>
          <BarChart data={data.signups_by_day.map((d) => ({ label: dayLabel(d.day), value: d.n }))} label="New accounts" tone="s2" height={200} ariaLabel="New accounts per day" />
        </Card>
        <Card title="Opens on the previous active day" icon={Repeat}>
          <BarList ordered rows={bars(inOrder(data.opens_prev_day, OPENS_ORDER, (r) => r.bucket), (r) => `${r.bucket} ${r.bucket === "1" ? "open" : "opens"}`, (r) => r.n)} tone="s4" ariaLabel="App starts on the previous active day" />
        </Card>
      </div>

      <div className="grid-2">
        <Card title="Active days in the last 7" icon={Repeat}>
          <BarChart
            data={[...data.freq7].sort((a, b) => a.days_active - b.days_active).map((r) => ({ label: String(r.days_active), value: r.n }))}
            label="Reports"
            tone="s1"
            height={190}
            ariaLabel="Daily reports by days active in the last 7"
          />
        </Card>
        <Card title="Active days in the last 28" icon={Repeat}>
          <BarChart
            data={[...data.freq28].sort((a, b) => a.days_active - b.days_active).map((r) => ({ label: String(r.days_active), value: r.n }))}
            label="Reports"
            tone="s1"
            height={190}
            ariaLabel="Daily reports by days active in the last 28"
          />
        </Card>
      </div>

      <div className="grid-2">
        <Card title="Android version" icon={Smartphone}>
          <BarList rows={bars(data.android_api, (r) => (r.bucket && r.bucket !== "unknown" ? `API ${r.bucket}` : "Unknown"), (r) => r.n)} tone="s2" ariaLabel="Active users by Android API level" />
        </Card>
        <Card title="App language" icon={Languages}>
          <Donut slices={bars(data.locale, (r) => LOCALES[r.locale] ?? r.locale, (r) => r.n)} ariaLabel="Active users by app language" centerLabel="reports" />
        </Card>
      </div>
    </div>
  );
}

function Figure({ label, value }: { label: string; value: string }) {
  return (
    <div className="figure">
      <span className="figure-label">{label}</span>
      <span className="figure-value">{value}</span>
    </div>
  );
}

function Versions({ data }: { data: UsageReply }) {
  const ranked = [...data.versions].sort((a, b) => b.active - a.active);
  // The versions most used in the last two weeks get a colour, so a long range
  // still names the current releases; the stack runs newest at the bottom.
  const recent = new Map<string, number>();
  for (const day of data.versions_by_day.slice(-14)) {
    for (const [version, n] of Object.entries(day.versions)) recent.set(version, (recent.get(version) ?? 0) + n);
  }
  const top = [...recent.entries()]
    .sort((a, b) => b[1] - a[1])
    .slice(0, TOP_VERSIONS)
    .map(([version]) => version)
    .sort((a, b) => b.localeCompare(a, "en", { numeric: true }));
  const series = [
    ...top.map((version, index) => ({ key: version, label: version, tone: TONES[index] ?? "muted" })),
    ...(ranked.length > top.length ? [{ key: "__other", label: "Other", tone: "muted" as const }] : []),
  ];
  const values = (key: string) =>
    data.versions_by_day.map((d) =>
      key === "__other" ? sum(Object.entries(d.versions).filter(([v]) => !top.includes(v)).map(([, n]) => n)) : (d.versions[key] ?? 0),
    );
  // Bottom of the stack is the newest version: its growth reads from the axis.
  const stacked = series.map((s) => ({ ...s, values: values(s.key) }));
  return (
    <div className="grid-wide">
      <Card title="Version adoption" icon={Smartphone}>
        <ShareArea labels={data.versions_by_day.map((d) => dayLabel(d.day))} series={stacked} height={240} ariaLabel="Share of active users by app version per day" />
      </Card>
      <Card title="Versions in this range" icon={UserCheck} className="card-flush">
        <div className="table-wrap table-plain">
          <table className="table">
            <thead>
              <tr>
                <th>Version</th>
                <th className="num">Active</th>
                <th>Share</th>
              </tr>
            </thead>
            <tbody>
              {ranked.slice(0, 8).map((v) => (
                <tr key={v.app_version}>
                  <td>
                    <b>{v.app_version}</b>
                  </td>
                  <td className="num">{count(v.active)}</td>
                  <td className="share-cell">
                    <Meter value={v.share} max={1} label={`${v.app_version}: ${rate(v.share)}`} />
                    <span>{rate(v.share)}</span>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        {ranked.length > 8 ? <p className="card-foot">{ranked.length - 8} older versions not shown.</p> : null}
      </Card>
    </div>
  );
}
