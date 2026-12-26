import { CircleCheck, CircleHelp, CircleMinus, CircleX, Gauge, TriangleAlert, type LucideIcon } from "lucide-react";
import * as ops from "../api/ops";
import type { LimitItem, LimitState } from "../api/types";
import { compact, count, detailText, percent, until, when, words } from "../lib/format";
import { useLoad } from "../lib/useLoad";
import { GroupBlock, SlimRow } from "../ui/groups";
import { EmptyState, Load, Meter, PageHeader, Refresh } from "../ui/layout";

const REFRESH_MS = 60_000;

const STATE: Record<LimitState, { label: string; icon: LucideIcon; tone: "green" | "warn" | "bad" | "off" }> = {
  ok: { label: "OK", icon: CircleCheck, tone: "green" },
  warning: { label: "Running low", icon: TriangleAlert, tone: "warn" },
  exhausted: { label: "Exhausted", icon: CircleX, tone: "bad" },
  down: { label: "Down", icon: CircleX, tone: "bad" },
  unknown: { label: "Unknown", icon: CircleHelp, tone: "off" },
  disabled: { label: "Off", icon: CircleMinus, tone: "off" },
};

const WINDOW: Record<string, string> = {
  day: "per day",
  second: "per second",
  request: "per request",
  concurrent: "at once",
  session: "per session",
  now: "live",
  "5h": "per 5 hours",
  week: "per week",
  month: "per month",
  total: "in total",
};

// Live modes as plain words: the chat gateway's (server/ai_services.py
// gateway_status) and Wikimedia's (server/routes_admin_insights.py).
const MODE: Record<string, string> = {
  off: "Off",
  serving: "Serving",
  low: "Serving, limits running low",
  exhausted: "No account has limits left",
  unreachable: "Not answering",
  rejecting: "Refusing calls",
  idle: "No traffic yet",
  identified: "Contact set",
  identified_by_address: "Public address as contact",
  anonymous: "No contact, lowest rate tier",
  throttled: "Throttled, backing off",
  throttled_recently: "Throttled a moment ago",
};

const SOURCE: Record<string, string> = {
  config: "Server config",
  live: "Live counter",
  account_service: "Account service",
  upstream_headers: "Upstream reply headers",
  gateway: "Gateway usage and replies",
};

const SEVERITY: LimitState[] = ["down", "exhausted", "warning", "ok", "unknown", "disabled"];
const SUMMARY_WORD: Record<LimitState, string> = {
  ok: "OK",
  warning: "running low",
  exhausted: "exhausted",
  down: "down",
  unknown: "unknown",
  disabled: "off",
};

export function LimitsPage() {
  const state = useLoad(() => ops.limits(), [], REFRESH_MS);
  return (
    <>
      <PageHeader title="Limits" subtitle="Budgets, quotas and rate limits of every service the app depends on.">
        <Refresh loading={state.loading} onClick={state.reload} />
      </PageHeader>
      <Load state={state}>
        {(reply) => {
          // Services in the order the server lists them: a new one just appears.
          const services = [...new Set(reply.items.map((item) => item.service))];
          if (!services.length) return <EmptyState icon={Gauge} title="No limits reported" />;
          return (
            <div className="stack">
              <div className="groups">
                {services.map((service) => (
                  <ServiceGroup key={service} service={service} items={reply.items.filter((item) => item.service === service)} />
                ))}
              </div>
              <p className="foot-note">Checked {when(reply.generated_at)}</p>
            </div>
          );
        }}
      </Load>
    </>
  );
}

function stateOf(item: LimitItem): LimitState {
  return item.state in STATE ? item.state : "unknown";
}

function ServiceGroup({ service, items }: { service: string; items: LimitItem[] }) {
  const states = items.map(stateOf);
  const worst = SEVERITY.find((value) => states.includes(value)) ?? "ok";
  const headline: LimitState = worst;
  const summary = SEVERITY.filter((value) => states.includes(value))
    .map((value) => `${states.filter((s) => s === value).length} ${SUMMARY_WORD[value]}`)
    .join(", ");
  const problem = headline === "exhausted" || headline === "warning" || headline === "down";
  return (
    <GroupBlock
      id={"limits." + service}
      title={service}
      summary={summary}
      tone={STATE[headline].tone}
      pill={STATE[headline].label}
      defaultOpen={problem}
    >
      {[...items]
        .sort((a, b) => SEVERITY.indexOf(stateOf(a)) - SEVERITY.indexOf(stateOf(b)))
        .map((item) => (
          <LimitRow key={item.key} item={item} />
        ))}
    </GroupBlock>
  );
}

/** What a row says when it has no number: the server's reason, never a bare blank. */
function noFigure(item: LimitItem): string {
  const reason = item.details?.reason ?? item.details?.note;
  return typeof reason === "string" && reason ? `No data: ${words(reason).toLowerCase()}` : "No data yet";
}

function LimitRow({ item }: { item: LimitItem }) {
  const state = STATE[stateOf(item)];
  const metered = item.limit !== null && item.used !== null && item.limit > 0;
  const per = WINDOW[item.window] ?? words(item.window).toLowerCase();
  const mode = typeof item.details?.mode === "string" ? item.details.mode : null;
  // A backend in use whose usage figures cannot be read: say so in the row,
  // the reason is in its details (usage note).
  const bare = item.details?.limit_figures === false && mode !== "off" && mode !== "idle";
  const figures =
    item.kind === "status" && mode
      ? (MODE[mode] ?? words(mode)) + (bare ? ", no limit figures" : "")
      : item.used !== null && item.limit !== null
      ? `${compact(item.used)} of ${compact(item.limit)} ${item.unit}`
      : item.limit !== null
        ? `${compact(item.limit)} ${item.unit}`
        : item.used !== null
          ? `${compact(item.used)} ${item.unit} used`
          : noFigure(item);
  const details: [string, React.ReactNode][] = [
    ["Kind", words(item.kind)],
    ["Window", words(per)],
    ...(metered ? ([["Used", percent(item.used ?? 0, item.limit ?? 0)]] as [string, string][]) : []),
    ...(item.remaining !== null ? ([["Left", count(item.remaining)]] as [string, string][]) : []),
    ...(item.resets_at ? ([["Resets", `${when(item.resets_at)}, ${until(item.resets_at)}`]] as [string, string][]) : []),
    ["Source", SOURCE[item.source] ?? words(item.source)],
    ...(item.updated_at ? ([["Updated", when(item.updated_at)]] as [string, string][]) : []),
    ...Object.entries(item.details ?? {}).map(([key, value]): [string, string] => [
      words(key),
      // Detail keys ending in "_at" are epoch seconds.
      typeof value === "number" && key.endsWith("_at") ? when(value) : detailText(value),
    ]),
  ];
  return (
    <SlimRow
      icon={state.icon}
      tone={state.tone}
      name={item.name}
      summary={`${words(item.kind)}, ${per}`}
      middle={
        <span className="limit-line">
          {metered ? (
            <Meter value={item.used ?? 0} max={item.limit ?? 0} tone={state.tone} label={`${item.name}: ${percent(item.used ?? 0, item.limit ?? 0)} used`} />
          ) : (
            <span className="limit-nometer" />
          )}
          <span className="limit-figure">{figures}</span>
          <span className="limit-reset">{item.resets_at ? `Resets ${until(item.resets_at)}` : ""}</span>
        </span>
      }
      pill={state.label}
      details={details}
    />
  );
}
