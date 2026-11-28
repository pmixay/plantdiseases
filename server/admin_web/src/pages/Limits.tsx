import { CircleCheck, CircleHelp, CircleMinus, CircleX, Gauge, TriangleAlert, type LucideIcon } from "lucide-react";
import * as ops from "../api/ops";
import type { LimitItem, LimitState } from "../api/types";
import { count, percent, until, when, words } from "../lib/format";
import { useLoad } from "../lib/useLoad";
import { DetailCard } from "../ui/details";
import { Chip, EmptyState, Load, Meter, PageHeader, Refresh } from "../ui/layout";

const REFRESH_MS = 60_000;

const STATE: Record<LimitState, { label: string; icon: LucideIcon; tone: "green" | "warn" | "bad" | "off" }> = {
  ok: { label: "OK", icon: CircleCheck, tone: "green" },
  warning: { label: "Running low", icon: TriangleAlert, tone: "warn" },
  exhausted: { label: "Exhausted", icon: CircleX, tone: "bad" },
  unknown: { label: "Unknown", icon: CircleHelp, tone: "off" },
  disabled: { label: "Off", icon: CircleMinus, tone: "off" },
};

const WINDOW: Record<string, string> = {
  day: "per day",
  second: "per second",
  request: "per request",
  concurrent: "at once",
  session: "per session",
};

const SOURCE: Record<string, string> = {
  config: "Server config",
  live: "Live counter",
  account_service: "Account service",
  upstream_headers: "Upstream reply headers",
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
              {services.map((service) => (
                <section key={service}>
                  <h2 className="section-title">{service}</h2>
                  <div className="grid-cards">
                    {reply.items
                      .filter((item) => item.service === service)
                      .map((item) => (
                        <LimitCard key={item.key} item={item} />
                      ))}
                  </div>
                </section>
              ))}
              <p className="foot-note">Checked {when(reply.generated_at)}</p>
            </div>
          );
        }}
      </Load>
    </>
  );
}

function LimitCard({ item }: { item: LimitItem }) {
  const state = STATE[item.state] ?? STATE.unknown;
  const Icon = state.icon;
  const metered = item.limit !== null && item.used !== null && item.limit > 0;
  const details = {
    ...item.details,
    source: SOURCE[item.source] ?? words(item.source),
    ...(item.updated_at ? { updated: when(item.updated_at) } : {}),
  };
  return (
    <DetailCard className={`status-card state-${state.tone}`} details={details}>
      <div className="status-head">
        <span className="state-icon">
          <Icon size={22} aria-hidden="true" />
        </span>
        <h3>{item.name}</h3>
        <Chip tone={state.tone}>{state.label}</Chip>
      </div>
      <div className="limit-figures">
        {item.used !== null ? (
          <span className="limit-used">{count(item.used)}</span>
        ) : item.limit !== null ? (
          <span className="limit-used">{count(item.limit)}</span>
        ) : (
          <span className="limit-used">-</span>
        )}
        <span className="limit-of">
          {item.used !== null && item.limit !== null ? `of ${count(item.limit)} ` : ""}
          {item.unit} {WINDOW[item.window] ?? words(item.window).toLowerCase()}
        </span>
      </div>
      {metered ? (
        <Meter value={item.used ?? 0} max={item.limit ?? 0} tone={state.tone} label={`${item.name}: ${percent(item.used ?? 0, item.limit ?? 0)} used`} />
      ) : null}
      <div className="limit-foot">
        <Chip>{words(item.kind)}</Chip>
        {metered ? <span>{percent(item.used ?? 0, item.limit ?? 0)} used</span> : null}
        {item.remaining !== null ? <span>{count(item.remaining)} left</span> : null}
        {item.resets_at ? <span>Resets {until(item.resets_at)}</span> : null}
      </div>
    </DetailCard>
  );
}
