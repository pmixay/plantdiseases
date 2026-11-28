import { CreditCard } from "lucide-react";
import * as ops from "../api/ops";
import type { SubscriptionsReply } from "../api/types";
import { BarChart, BarList, Donut, StatTile } from "../charts";
import { count, dayLabel, words } from "../lib/format";
import { useLoad } from "../lib/useLoad";
import { Card, Chip, ErrorNote, PageHeader, Refresh } from "../ui/layout";
import { PendingMetrics } from "./Pending";

export function OverviewPage() {
  const state = useLoad(() => ops.subscriptions(), []);
  return (
    <>
      <PageHeader title="Overview">
        <Refresh loading={state.loading} onClick={state.reload} />
      </PageHeader>
      <div className="stack">
        {state.error ? <ErrorNote text={state.error} /> : null}
        {state.data ? <Subscriptions data={state.data} /> : null}
        <PendingMetrics />
      </div>
    </>
  );
}

function Subscriptions({ data }: { data: SubscriptionsReply }) {
  const active = data.by_state.find((item) => item.state === "active")?.n;
  const recent = data.new_by_day.reduce((sum, item) => sum + item.n, 0);
  const hasDetail = data.available && data.total > 0;
  return (
    <>
      <div className="tiles tiles-4">
        <StatTile
          accent
          icon={CreditCard}
          label="Subscriptions"
          value={data.available ? count(data.total) : "-"}
          hint={
            !data.available
              ? "The account service did not answer"
              : !data.billing_enabled
                ? "Billing off"
                : active !== undefined
                  ? `${count(active)} active`
                  : undefined
          }
          spark={hasDetail && data.new_by_day.length > 1 ? data.new_by_day.map((item) => item.n) : undefined}
        />
        {hasDetail ? (
          <StatTile label="New in this period" value={count(recent)} hint={`${data.new_by_day.length} days`} />
        ) : null}
      </div>
      <Card
        title="Subscriptions"
        icon={CreditCard}
        actions={
          !data.available ? <Chip tone="off">Unavailable</Chip> : data.billing_enabled ? <Chip tone="green">Billing on</Chip> : <Chip tone="off">Billing off</Chip>
        }
      >
        {!data.available ? (
          <p className="plain">The account service did not report subscriptions.</p>
        ) : !hasDetail ? (
          <p className="plain">
            {data.billing_enabled ? "No subscriptions yet." : "Billing is switched off, so nobody can subscribe. There are no subscriptions."}
          </p>
        ) : (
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
              <BarChart
                data={data.new_by_day.map((item) => ({ label: dayLabel(item.day), value: item.n }))}
                label="New subscriptions"
                height={180}
                ariaLabel="New subscriptions per day"
              />
            </div>
          </div>
        )}
      </Card>
    </>
  );
}
