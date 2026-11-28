import { CircleCheck, CircleMinus, CircleX, TriangleAlert, type LucideIcon } from "lucide-react";
import * as ops from "../api/ops";
import type { ComponentState, StatusComponent, StatusReply } from "../api/types";
import { duration, when, words } from "../lib/format";
import { useLoad } from "../lib/useLoad";
import { DetailCard } from "../ui/details";
import { Chip, Load, PageHeader, Refresh } from "../ui/layout";

const REFRESH_MS = 30_000;
const GROUPS = ["models", "integrations", "accounts", "storage", "runtime"];
const GROUP_NAMES: Record<string, string> = {
  models: "Models",
  integrations: "Integrations",
  accounts: "Accounts",
  storage: "Storage",
  runtime: "Runtime",
};

export const STATE_ICON: Record<ComponentState, LucideIcon> = {
  up: CircleCheck,
  degraded: TriangleAlert,
  down: CircleX,
  disabled: CircleMinus,
};
const STATE_LABEL: Record<ComponentState, string> = { up: "Up", degraded: "Degraded", down: "Down", disabled: "Off" };
const OVERALL_TEXT: Record<StatusReply["overall"], string> = {
  up: "All systems are up",
  degraded: "Some components are degraded",
  down: "Something is down",
};

export function StatusPage() {
  const state = useLoad(() => ops.status(), [], REFRESH_MS);
  return (
    <>
      <PageHeader title="Status" subtitle="Live state of every part of the service. Refreshes every 30 seconds.">
        <Refresh loading={state.loading} onClick={state.reload} />
      </PageHeader>
      <Load state={state}>{(reply) => <StatusBody reply={reply} />}</Load>
    </>
  );
}

function StatusBody({ reply }: { reply: StatusReply }) {
  const groups = [...GROUPS, ...new Set(reply.components.map((c) => c.group).filter((g) => !GROUPS.includes(g)))];
  const tally = (wanted: ComponentState) => reply.components.filter((c) => c.state === wanted).length;
  const Icon = STATE_ICON[reply.overall];
  return (
    <div className="stack">
      <section className={`banner banner-${reply.overall}`}>
        <Icon size={34} aria-hidden="true" />
        <div className="banner-text">
          <h2>{OVERALL_TEXT[reply.overall]}</h2>
          <p>
            {tally("up")} up, {tally("degraded")} degraded, {tally("down")} down, {tally("disabled")} off
          </p>
        </div>
        <dl className="banner-facts">
          <div>
            <dt>Version</dt>
            <dd>{reply.server.version}</dd>
          </div>
          <div>
            <dt>Environment</dt>
            <dd>{reply.server.environment}</dd>
          </div>
          <div>
            <dt>Uptime</dt>
            <dd>{duration(reply.server.uptime_seconds)}</dd>
          </div>
          <div>
            <dt>Checked</dt>
            <dd>{when(reply.generated_at)}</dd>
          </div>
        </dl>
      </section>
      {groups.map((group) => {
        const items = reply.components.filter((c) => c.group === group);
        if (!items.length) return null;
        return (
          <section key={group}>
            <h2 className="section-title">{GROUP_NAMES[group] ?? words(group)}</h2>
            <div className="grid-cards">
              {items.map((component) => (
                <ComponentCard key={component.key} component={component} />
              ))}
            </div>
          </section>
        );
      })}
    </div>
  );
}

function ComponentCard({ component }: { component: StatusComponent }) {
  const state: ComponentState = component.state in STATE_ICON ? component.state : "down";
  const Icon = STATE_ICON[state];
  return (
    <DetailCard className={`status-card state-${state}`} details={component.details ?? {}}>
      <div className="status-head">
        <span className="state-icon">
          <Icon size={22} aria-hidden="true" />
        </span>
        <h3>{component.name}</h3>
        <Chip tone={state === "up" ? "green" : state === "degraded" ? "warn" : state === "down" ? "bad" : "off"}>{STATE_LABEL[state]}</Chip>
      </div>
      <p className="status-summary">{component.summary}</p>
    </DetailCard>
  );
}
