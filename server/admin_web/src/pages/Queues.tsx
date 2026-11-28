import { BellOff, EyeOff, Flag, Inbox, Scale, Snowflake, Tags, Undo2, Gavel } from "lucide-react";
import type { Go } from "../App";
import * as moderation from "../api/moderation";
import type { QueueItem, QueueKind } from "../api/types";
import { when, words } from "../lib/format";
import type { Access } from "../lib/roles";
import { useLoad } from "../lib/useLoad";
import { Button, IconButton, Tabs, type TabItem } from "../ui/controls";
import { useFeedback } from "../ui/feedback";
import { Chip, EmptyState, Load, PageHeader, Refresh } from "../ui/layout";
import { Author, OpenPost } from "./shared";

const KINDS: Record<QueueKind, Omit<TabItem<QueueKind>, "key">> = {
  reports: { label: "Reports", icon: Flag },
  hidden: { label: "Hidden", icon: EyeOff },
  appeals: { label: "Appeals", icon: Scale },
  rewards: { label: "Frozen discounts", icon: Snowflake },
  label_review: { label: "Label review", icon: Tags },
};

interface Props {
  access: Access;
  kind: QueueKind;
  onKind: (kind: QueueKind) => void;
  go: Go;
}

export function QueuesPage({ access, kind, onKind, go }: Props) {
  const active = access.queues.includes(kind) ? kind : (access.queues[0] ?? "label_review");
  const state = useLoad(() => moderation.queue(active), [active]);
  const tabs = access.queues.map((key) => ({ key, ...KINDS[key] }));
  return (
    <>
      <PageHeader title="Queues" subtitle="Work waiting for a decision.">
        <Refresh loading={state.loading} onClick={state.reload} />
      </PageHeader>
      <Tabs items={tabs} value={active} onChange={onKind} label="Queue" />
      <Load state={state}>
        {(queue) =>
          queue.kind !== active ? null : queue.items.length ? (
            <div className="stack">
              {queue.items.map((item, index) => (
                <QueueCard key={index} kind={active} item={item} access={access} go={go} reload={state.reload} />
              ))}
            </div>
          ) : (
            <EmptyState icon={Inbox} title="Nothing here" text="This queue is clear." />
          )
        }
      </Load>
    </>
  );
}

function QueueCard({ kind, item, access, go, reload }: { kind: QueueKind; item: QueueItem; access: Access; go: Go; reload: () => void }) {
  const { act, busy } = useFeedback();

  if (kind === "appeals") {
    const appealId = item.appeal_id;
    return (
      <article className="card item">
        <div className="item-head">
          <h3>Appeal against: {words(item.action) || "action"}</h3>
          {item.reason_code ? <Chip>{words(item.reason_code)}</Chip> : null}
          {item.space ? <Chip>{item.space}</Chip> : null}
          <span className="item-when">{when(item.created_at)}</span>
        </div>
        {item.text ? <p className="quote">{item.text}</p> : null}
        <div className="item-actions">
          <Author author={{ nickname: item.nickname, author_token: item.author_token }} access={access} go={go} />
          <span className="spacer" />
          <OpenPost postId={item.post_id} go={go} />
          {access.globalModerator && appealId ? (
            <>
              <IconButton
                icon={Gavel}
                label="Uphold the decision"
                disabled={busy}
                onClick={() => act(() => moderation.resolveAppeal(appealId, "uphold"), { after: reload })}
              />
              <IconButton
                icon={Undo2}
                label="Overturn the decision"
                tone="danger"
                disabled={busy}
                onClick={() =>
                  act(() => moderation.resolveAppeal(appealId, "overturn"), {
                    after: reload,
                    confirm: {
                      title: "Overturn this decision?",
                      text: "The original action is undone and the member is told.",
                      confirmLabel: "Overturn",
                      danger: true,
                    },
                  })
                }
              />
            </>
          ) : null}
        </div>
      </article>
    );
  }

  if (kind === "rewards") {
    const token = item.author_token;
    return (
      <article className="card item">
        <div className="item-head">
          <h3>{item.nickname || "Member"}</h3>
          {item.reason ? <Chip tone="warn">{words(item.reason)}</Chip> : null}
          <span className="item-when">{when(item.created_at)}</span>
        </div>
        <div className="item-actions">
          <Author author={{ nickname: item.nickname, author_token: token }} access={access} go={go} />
          <span className="spacer" />
          {access.admin && token ? (
            <Button
              icon={Snowflake}
              disabled={busy}
              onClick={() => act(() => moderation.setDiscountFrozen(token, false), { after: reload })}
            >
              Clear the freeze
            </Button>
          ) : null}
        </div>
      </article>
    );
  }

  if (kind === "label_review") {
    return (
      <article className="card item">
        <div className="item-head">
          <h3>{item.title || item.post_id || "Post"}</h3>
          {item.space ? <Chip>{item.space}</Chip> : null}
          <span className="item-when">{when(item.created_at)}</span>
        </div>
        <div className="facts">
          <span>
            AI label: <b>{words(item.ai_disease) || "unknown"}</b>
            {item.ai_confidence != null ? ` ${Math.round(item.ai_confidence * 100)}%` : ""}
          </span>
          <span>
            Community label: <b>{words(item.community_label) || "none"}</b>
          </span>
          <span>
            Marked not helpful: <b>{item.ai_not_helpful ?? 0}</b>
          </span>
        </div>
        <div className="item-actions">
          <span className="spacer" />
          <OpenPost postId={item.post_id} go={go} />
        </div>
      </article>
    );
  }

  const targetType = item.target_type;
  const targetId = item.target_id;
  const hidden = Boolean(item.state && item.state !== "visible");
  return (
    <article className={hidden ? "card item item-removed" : "card item"}>
      <div className="item-head">
        <h3>{words(targetType) || "Item"}</h3>
        {item.report_count ? (
          <Chip tone="bad" icon={Flag}>
            {item.report_count} {item.report_count === 1 ? "report" : "reports"}
          </Chip>
        ) : null}
        {item.space ? <Chip>{item.space}</Chip> : null}
        {item.state ? <Chip tone={hidden ? "warn" : "green"}>{words(item.state)}</Chip> : null}
        {(item.reasons ?? []).map((reason) => (
          <Chip key={reason}>{words(reason)}</Chip>
        ))}
      </div>
      {item.excerpt ? <p className="quote">{item.excerpt}</p> : null}
      <div className="item-actions">
        <Author author={item.author} access={access} go={go} />
        <span className="spacer" />
        <OpenPost postId={item.post_id} go={go} />
        {kind === "reports" && targetType && targetId && access.canModerate(item.space) ? (
          <IconButton
            icon={BellOff}
            label="Dismiss reports"
            disabled={busy}
            onClick={() => act(() => moderation.dismissReports(targetType, targetId), { after: reload })}
          />
        ) : null}
      </div>
    </article>
  );
}
