import { CalendarDays, CreditCard, Download, Globe, Leaf, ScanLine, Search, Smartphone, UserCheck, Users, UsersRound, type LucideIcon } from "lucide-react";
import type { Go } from "../App";
import * as metrics from "../api/metrics";
import * as ops from "../api/ops";
import type { DiseasesReply, GeoReply, ScansReply, SubscriptionsReply, UsageReply } from "../api/types";
import { BarChart, BarList, Donut, StackedBars, StatTile, type Series } from "../charts";
import { count, countryName, dayLabel, isCountryCode, percent, rate, words } from "../lib/format";
import { useRange } from "../lib/range";
import { useLoad, type Loaded } from "../lib/useLoad";
import type { PageKey } from "../nav";
import { Card, Chip, ErrorNote, Loading } from "../ui/layout";
import { last, MetricsHeader, nameOf, sum } from "./metricsShared";

const ACTIVE: Series[] = [
  { key: "guests", label: "Guests", tone: "s1" },
  { key: "accounts", label: "Signed in", tone: "s2" },
];
const SCANS: Series[] = [
  { key: "server", label: "Server", tone: "s1" },
  { key: "aqua", label: "Aqua on device", tone: "s3" },
];
/** Not diseases: left out of "top disease". */
const NOT_DISEASE = new Set(["healthy", "not_a_plant"]);

export function OverviewPage({ go }: { go: Go }) {
  const [days, range, setRange] = useRange();
  const usage = useLoad(() => metrics.usage(days), [days]);
  const scans = useLoad(() => metrics.scans(days), [days]);
  const diseases = useLoad(() => metrics.diseases(days), [days]);
  const geo = useLoad(() => metrics.geo(days), [days]);
  const subs = useLoad(() => ops.subscriptions(), []);
  const all = [usage, scans, diseases, geo, subs];
  const loading = all.some((state) => state.loading);
  const errors = [...new Set(all.map((state) => state.error).filter((error): error is string => Boolean(error)))];
  const booting = all.every((state) => state.data === null && !state.error);
  const open = (page: PageKey) => () => go.page(page);
  return (
    <>
      <MetricsHeader
        title="Overview"
        subtitle="The headline numbers. Every tile opens its page."
        range={range}
        onRange={setRange}
        loading={loading}
        onRefresh={() => all.forEach((state) => state.reload())}
      />
      {booting ? (
        <Loading />
      ) : (
        <div className="stack">
          {errors.map((error) => (
            <ErrorNote key={error} text={error} />
          ))}
          <Tiles usage={usage.data} scans={scans.data} diseases={diseases.data} geo={geo.data} subs={subs} days={days} open={open} />
          <div className="grid-2">
            <Card title="Active users per day" icon={Users}>
              {usage.data ? (
                <StackedBars
                  data={usage.data.by_day.map((d) => ({ label: dayLabel(d.day), values: { guests: d.guests, accounts: d.accounts } }))}
                  series={ACTIVE}
                  height={220}
                  ariaLabel="Active users per day, guests and signed in"
                />
              ) : (
                <Placeholder state={usage} />
              )}
            </Card>
            <Card title="Scans per day" icon={ScanLine}>
              {scans.data ? (
                <StackedBars
                  data={scans.data.by_day.map((d) => ({ label: dayLabel(d.day), values: { server: d.server, aqua: d.aqua } }))}
                  series={SCANS}
                  height={220}
                  ariaLabel="Scans per day, on the server and on device"
                />
              ) : (
                <Placeholder state={scans} />
              )}
            </Card>
          </div>
          {subs.data && subs.data.available && subs.data.total > 0 ? <Subscriptions data={subs.data} /> : null}
        </div>
      )}
    </>
  );
}

function Placeholder({ state }: { state: Loaded<unknown> }) {
  return state.error ? <p className="plain">Not loaded.</p> : <Loading />;
}

interface TileProps {
  usage: UsageReply | null;
  scans: ScansReply | null;
  diseases: DiseasesReply | null;
  geo: GeoReply | null;
  subs: Loaded<SubscriptionsReply>;
  days: number;
  open: (page: PageKey) => () => void;
}

function Tiles({ usage, scans, diseases, geo, subs, days, open }: TileProps) {
  const byDay = usage?.by_day ?? [];
  const today = last(byDay);
  const yesterday = byDay[byDay.length - 2];
  const wau = last(usage?.wau ?? []);
  const mau = last(usage?.mau ?? []);
  const periodInstalls = sum(byDay.map((d) => d.installs));
  const periodActive = sum(byDay.map((d) => d.active));
  const periodAccounts = sum(byDay.map((d) => d.accounts));

  const scanDays = scans?.by_day ?? [];
  const scanToday = last(scanDays);
  // Aqua scans arrive in the next day's report, so the latest full day is yesterday.
  const aquaYesterday = scanDays[scanDays.length - 2];
  const identify = scans?.identify.by_day ?? [];

  const topDisease = [...(diseases?.classes ?? [])].filter((c) => !NOT_DISEASE.has(c.class)).sort((a, b) => b.total - a.total)[0];
  const diagnosed = sum((diseases?.classes ?? []).map((c) => c.total));
  const topCountry = geo?.available
    ? [...geo.countries].filter((c) => isCountryCode(c.country) && c.active !== null).sort((a, b) => (b.active ?? 0) - (a.active ?? 0))[0]
    : undefined;

  const usageTile = (label: string, icon: LucideIcon, value: string, hint?: string, spark?: number[], accent?: boolean) => (
    <StatTile accent={accent} icon={icon} label={label} value={usage ? value : "-"} hint={usage ? hint : undefined} spark={usage ? spark : undefined} onOpen={open("usage")} openLabel="Open Usage" />
  );
  const sub = subs.data;
  const subsActive = sub?.by_state.find((item) => item.state === "active")?.n;
  return (
    <div className="tiles">
      {usageTile(
        "Active today",
        Users,
        count(today?.active),
        yesterday ? `Yesterday ${count(yesterday.active)}` : undefined,
        byDay.map((d) => d.active),
        true,
      )}
      {usageTile("Weekly active", CalendarDays, count(wau?.active), mau && wau ? `${percent(today?.active ?? 0, wau.active)} of them came today` : undefined, usage?.wau.map((w) => w.active))}
      {usageTile("Monthly active", CalendarDays, count(mau?.active), wau && mau ? `Weekly is ${percent(wau.active, mau.active)} of monthly` : undefined, usage?.mau.map((m) => m.active))}
      {usageTile("Installs today", Download, count(today?.installs), `${count(periodInstalls)} in ${days} days`, byDay.map((d) => d.installs))}
      {usageTile(
        "Signed in share",
        UserCheck,
        rate(today?.account_share),
        periodActive ? `${percent(periodAccounts, periodActive)} over ${days} days` : undefined,
        byDay.map((d) => Math.round(d.account_share * 1000)),
      )}
      {usageTile("Active accounts", UsersRound, count(usage?.accounts_active.d30), usage ? `${count(usage.accounts_active.d7)} in 7 days, ${count(usage.accounts_active.d1)} today` : undefined)}
      <StatTile
        icon={ScanLine}
        label="Server scans today"
        value={scans ? count(scanToday?.server) : "-"}
        hint={scans ? `${count(sum(scanDays.map((d) => d.server)))} in ${days} days` : undefined}
        spark={scans ? scanDays.map((d) => d.server) : undefined}
        onOpen={open("scans")}
        openLabel="Open Scans"
      />
      <StatTile
        icon={Smartphone}
        label="Aqua scans yesterday"
        value={scans ? count(aquaYesterday?.aqua) : "-"}
        hint={scans ? `${count(sum(scanDays.map((d) => d.aqua)))} in ${days} days` : undefined}
        spark={scans ? scanDays.slice(0, -1).map((d) => d.aqua) : undefined}
        sparkTone="s3"
        onOpen={open("scans")}
        openLabel="Open Scans"
      />
      <StatTile
        icon={Search}
        label="Plant identifications"
        value={scans ? count(sum(identify.map((d) => d.n))) : "-"}
        hint={scans ? `${count(last(identify)?.n)} today` : undefined}
        spark={scans ? identify.map((d) => d.n) : undefined}
        sparkTone="s2"
        onOpen={open("scans")}
        openLabel="Open Scans"
      />
      <StatTile
        icon={Leaf}
        label="Top disease"
        value={topDisease ? nameOf(topDisease.class) : "-"}
        hint={topDisease ? `${count(topDisease.total)} scans, ${percent(topDisease.total, diagnosed)} of results` : undefined}
        onOpen={open("diseases")}
        openLabel="Open Diseases"
      />
      <StatTile
        icon={Globe}
        label="Top country"
        value={topCountry ? countryName(topCountry.country) : "-"}
        hint={geo && !geo.available ? "Geo lookup is not set up" : topCountry ? `${count(topCountry.active)} active, ${rate(topCountry.share)} of users` : undefined}
        onOpen={open("geo")}
        openLabel="Open Geo"
      />
      <StatTile
        icon={CreditCard}
        label="Subscriptions"
        value={sub?.available ? count(sub.total) : "-"}
        hint={
          subs.error
            ? "Not loaded"
            : !sub
              ? undefined
              : !sub.available
                ? "The account service did not answer"
                : !sub.billing_enabled
                  ? "Billing off"
                  : subsActive !== undefined
                    ? `${count(subsActive)} active`
                    : undefined
        }
        spark={sub?.available && sub.total > 0 && sub.new_by_day.length > 1 ? sub.new_by_day.map((item) => item.n) : undefined}
        onOpen={open("subscriptions")}
        openLabel="Open Subscriptions"
      />
    </div>
  );
}

function Subscriptions({ data }: { data: SubscriptionsReply }) {
  return (
    <Card title="Subscriptions" icon={CreditCard} actions={data.billing_enabled ? <Chip tone="green">Billing on</Chip> : <Chip tone="off">Billing off</Chip>}>
      <div className="grid-3">
        <div>
          <h3 className="sub-title">By state</h3>
          <Donut slices={data.by_state.map((item) => ({ label: words(item.state), value: item.n }))} ariaLabel="Subscriptions by state" centerLabel="total" />
        </div>
        <div>
          <h3 className="sub-title">By plan</h3>
          <BarList rows={data.by_plan.map((item) => ({ label: item.plan, value: item.n }))} ariaLabel="Subscriptions by plan" />
        </div>
        <div>
          <h3 className="sub-title">New per day</h3>
          <BarChart data={data.new_by_day.map((item) => ({ label: dayLabel(item.day), value: item.n }))} label="New subscriptions" height={180} ariaLabel="New subscriptions per day" />
        </div>
      </div>
    </Card>
  );
}
