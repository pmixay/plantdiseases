import { CircleCheck, CircleMinus, CircleX, TriangleAlert, type LucideIcon } from "lucide-react";
import * as ops from "../api/ops";
import type { ComponentState, StatusComponent, StatusReply } from "../api/types";
import { detailText, duration, when, words } from "../lib/format";
import { useLoad } from "../lib/useLoad";
import { GroupBlock, SlimRow, type Tone } from "../ui/groups";
import { Load, PageHeader, Refresh } from "../ui/layout";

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
      <div className="groups">
        {groups.map((group) => {
          const items = reply.components.filter((c) => c.group === group);
          if (!items.length) return null;
          return <StatusGroup key={group} group={group} items={items} />;
        })}
      </div>
    </div>
  );
}

const TONE: Record<ComponentState, Tone> = { up: "green", degraded: "warn", down: "bad", disabled: "off" };
const SUMMARY_WORD: Record<ComponentState, string> = { up: "operational", degraded: "degraded", down: "down", disabled: "off" };
const SEVERITY: ComponentState[] = ["down", "degraded", "up", "disabled"];

function stateOf(component: StatusComponent): ComponentState {
  return component.state in STATE_ICON ? component.state : "down";
}

function StatusGroup({ group, items }: { group: string; items: StatusComponent[] }) {
  const states = items.map(stateOf);
  // "Off" is not a problem: a group of up and off items reads up.
  const headline: ComponentState = SEVERITY.find((state) => states.includes(state)) ?? "up";
  const summary = SEVERITY.filter((state) => states.includes(state))
    .map((state) => `${states.filter((s) => s === state).length} ${SUMMARY_WORD[state]}`)
    .join(", ");
  const problem = headline === "down" || headline === "degraded";
  return (
    <GroupBlock
      id={"status." + group}
      title={GROUP_NAMES[group] ?? words(group)}
      summary={summary}
      tone={TONE[headline]}
      pill={problem ? STATE_LABEL[headline] : headline === "disabled" ? "Off" : "Operational"}
      defaultOpen={problem}
    >
      {[...items]
        .sort((a, b) => SEVERITY.indexOf(stateOf(a)) - SEVERITY.indexOf(stateOf(b)))
        .map((component) => {
          const state = stateOf(component);
          return (
            <SlimRow
              key={component.key}
              icon={STATE_ICON[state]}
              tone={TONE[state]}
              name={component.name}
              summary={component.summary}
              pill={STATE_LABEL[state]}
              details={Object.entries(component.details ?? {}).map(([key, value]): [string, React.ReactNode] => [words(key), detailText(value)])}
            />
          );
        })}
    </GroupBlock>
  );
}
