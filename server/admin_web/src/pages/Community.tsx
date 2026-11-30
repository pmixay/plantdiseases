import { Flag, Gavel, Heart, LayoutGrid, MessageCircle, MessagesSquare, PenLine, Share2, SmilePlus, UserCheck, UserPlus, type LucideIcon } from "lucide-react";
import * as metrics from "../api/metrics";
import type { CommunityDay, CommunityReply } from "../api/types";
import { BarList, Donut, LineArea, StackedBars, StatTile, type Series, type SeriesTone } from "../charts";
import { count, dayLabel } from "../lib/format";
import { useRange } from "../lib/range";
import { useLoad } from "../lib/useLoad";
import { Card, EmptyState, Load } from "../ui/layout";
import { MetricsHeader, nameOf, sum } from "./metricsShared";

type Measure = Exclude<keyof CommunityDay, "day">;

const MEASURES: { key: Measure; label: string; icon: LucideIcon; tone: SeriesTone }[] = [
  { key: "posts", label: "Posts", icon: PenLine, tone: "s1" },
  { key: "answers", label: "Answers", icon: MessageCircle, tone: "s2" },
  { key: "likes", label: "Likes", icon: Heart, tone: "s5" },
  { key: "reactions", label: "Reactions", icon: SmilePlus, tone: "s3" },
  { key: "follows", label: "Follows", icon: UserPlus, tone: "s4" },
  { key: "shared_scans", label: "Shared scans", icon: Share2, tone: "s6" },
  { key: "reports", label: "Reports", icon: Flag, tone: "bad" },
  { key: "active_authors", label: "Active authors", icon: UserCheck, tone: "s8" },
];

const WRITING: Series[] = [
  { key: "posts", label: "Posts", tone: "s1" },
  { key: "answers", label: "Answers", tone: "s2" },
];
const ENGAGING: Series[] = [
  { key: "likes", label: "Likes", tone: "s5" },
  { key: "reactions", label: "Reactions", tone: "s3" },
  { key: "follows", label: "Follows", tone: "s4" },
];

export function CommunityPage() {
  const [days, range, setRange] = useRange();
  const state = useLoad(() => metrics.community(days), [days]);
  return (
    <>
      <MetricsHeader
        title="Community"
        subtitle="Forum activity per day. Totals only, no member is singled out."
        range={range}
        onRange={setRange}
        loading={state.loading}
        onRefresh={state.reload}
      />
      <Load state={state}>{(data) => <CommunityBody data={data} />}</Load>
    </>
  );
}

function CommunityBody({ data }: { data: CommunityReply }) {
  const total = (key: Measure) => data.totals[key] ?? sum(data.by_day.map((d) => d[key]));
  const labels = data.by_day.map((d) => dayLabel(d.day));
  if (MEASURES.every((m) => total(m.key) === 0)) {
    return <EmptyState icon={MessagesSquare} title="No community activity in this range" text="Nothing was posted, answered or liked." />;
  }
  return (
    <div className="stack">
      <div className="tiles">
        {MEASURES.map((m, index) => (
          <StatTile
            key={m.key}
            accent={index === 0}
            icon={m.icon}
            label={m.label}
            value={count(total(m.key))}
            hint={`${count(data.by_day[data.by_day.length - 1]?.[m.key] ?? 0)} today`}
            spark={data.by_day.map((d) => d[m.key])}
            sparkTone={m.tone}
          />
        ))}
      </div>

      <div className="grid-2">
        <Card title="Posts and answers per day" icon={PenLine}>
          <StackedBars data={data.by_day.map((d) => ({ label: dayLabel(d.day), values: { posts: d.posts, answers: d.answers } }))} series={WRITING} height={220} ariaLabel="Posts and answers per day" />
        </Card>
        <Card title="Likes, reactions and follows per day" icon={Heart}>
          <StackedBars
            data={data.by_day.map((d) => ({ label: dayLabel(d.day), values: { likes: d.likes, reactions: d.reactions, follows: d.follows } }))}
            series={ENGAGING}
            height={220}
            ariaLabel="Likes, reactions and follows per day"
          />
        </Card>
      </div>

      <div className="grid-2">
        <Card title="Active authors per day" icon={UserCheck}>
          <LineArea labels={labels} series={[{ key: "authors", label: "Active authors", tone: "s8", area: true, values: data.by_day.map((d) => d.active_authors) }]} height={200} ariaLabel="Members who posted or answered, per day" />
        </Card>
        <Card title="Shared scans and reports per day" icon={Share2}>
          <LineArea
            labels={labels}
            series={[
              { key: "shared", label: "Shared scans", tone: "s6", values: data.by_day.map((d) => d.shared_scans) },
              { key: "reports", label: "Reports", tone: "bad", values: data.by_day.map((d) => d.reports) },
            ]}
            height={200}
            ariaLabel="Scans shared to the community and reports filed, per day"
          />
        </Card>
      </div>

      <div className="grid-3">
        <Card title="By space" icon={LayoutGrid}>
          <BarList rows={data.by_space.map((s) => ({ label: s.space, value: s.posts + s.answers }))} ariaLabel="Posts and answers by space" />
        </Card>
        <Card title="Post kind" icon={MessagesSquare}>
          <Donut slices={data.by_kind.map((k) => ({ label: nameOf(k.kind), value: k.n }))} ariaLabel="Posts by kind" centerLabel="posts" />
        </Card>
        <Card title="Moderation actions" icon={Gavel}>
          <BarList rows={data.mod_actions.map((a) => ({ label: nameOf(a.action), value: a.n }))} tone="s4" ariaLabel="Moderation actions by type" />
        </Card>
      </div>
    </div>
  );
}
