import { useState } from "react";
import {
  Bot,
  BotOff,
  BellOff,
  CircleAlert,
  CircleCheck,
  CircleHelp,
  CircleMinus,
  EyeOff,
  Flag,
  Gavel,
  Images,
  Inbox,
  LoaderCircle,
  RotateCcw,
  Scale,
  ShieldAlert,
  Snowflake,
  Tags,
  Undo2,
  type LucideIcon,
} from "lucide-react";
import type { Go } from "../App";
import * as moderation from "../api/moderation";
import type { AiFilter, AiState, AiVerdict, QueueItem, QueueKind } from "../api/types";
import { when, words } from "../lib/format";
import type { Access } from "../lib/roles";
import { useLoad } from "../lib/useLoad";
import { Button, IconButton, Segmented, Tabs, Tip, type TabItem } from "../ui/controls";
import { useFeedback } from "../ui/feedback";
import { Chip, EmptyState, Load, PageHeader, Refresh } from "../ui/layout";
import { Author, OpenPost } from "./shared";

const KINDS: Record<QueueKind, Omit<TabItem<QueueKind>, "key">> = {
  reports: { label: "Reports", icon: Flag },
  ai_dismissed: { label: "Dismissed by AI", icon: BotOff },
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
  const [ai, setAi] = useState<AiFilter>("needs_review");
  const state = useLoad(() => moderation.queue(active, ai), [active, ai]);
  const tabs = access.queues.map((key) => ({ key, ...KINDS[key] }));
  return (
    <>
      <PageHeader title="Queues" subtitle="Work waiting for a decision.">
        <Refresh loading={state.loading} onClick={state.reload} />
      </PageHeader>
      <Tabs items={tabs} value={active} onChange={onKind} label="Queue" />
      {active === "reports" ? (
        <div className="queue-tools">
          <Segmented<AiFilter>
            value={ai}
            options={["needs_review", "all"]}
            onChange={setAi}
            labelOf={(value) => (value === "all" ? "All reports" : "Needs review")}
            label="Which reports"
          />
          <span className="queue-tools-note">
            {ai === "all" ? "Includes reports the AI pre-check found no violation in." : "Reports the AI pre-check dismissed are in their own queue."}
          </span>
        </div>
      ) : active === "ai_dismissed" ? (
        <div className="queue-tools">
          <span className="queue-tools-note">The AI pre-check found no violation in these. Reopen one to put its reports back in the queue.</span>
        </div>
      ) : null}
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
  const showAi = kind === "reports" || kind === "ai_dismissed";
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
        {kind === "ai_dismissed" && item.dismissed_at ? <span className="item-when">Dismissed {when(item.dismissed_at)}</span> : null}
      </div>
      {showAi ? <AiLine ai={item.ai ?? null} /> : null}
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
        {kind === "ai_dismissed" && targetType && targetId && access.globalModerator ? (
          <IconButton
            icon={RotateCcw}
            label="Reopen reports"
            disabled={busy}
            onClick={() => act(() => moderation.reopenReports(targetType, targetId), { after: reload })}
          />
        ) : null}
      </div>
    </article>
  );
}

const AI: Record<AiState, { label: string; tone: "plain" | "green" | "warn" | "bad" | "off"; icon: LucideIcon }> = {
  violation: { label: "Violation likely", tone: "bad", icon: ShieldAlert },
  unclear: { label: "Unclear", tone: "warn", icon: CircleHelp },
  no_violation: { label: "No violation", tone: "green", icon: CircleCheck },
  pending: { label: "Pending", tone: "off", icon: LoaderCircle },
  error: { label: "Error", tone: "off", icon: CircleAlert },
  skipped: { label: "Skipped", tone: "off", icon: CircleMinus },
};

/** The AI pre-check's verdict: a pill with reason and confidence, the summary on hover. */
function AiLine({ ai }: { ai: AiVerdict | null }) {
  if (!ai) {
    return (
      <div className="ai-line">
        <Chip tone="off" icon={Bot}>
          AI: not checked
        </Chip>
      </div>
    );
  }
  const look = AI[ai.state] ?? AI.error;
  const parts = [look.label];
  if (ai.reason_code) parts.push(words(ai.reason_code));
  if (ai.confidence !== null && ai.confidence !== undefined) parts.push(`${Math.round(ai.confidence * 100)}%`);
  const pill = (
    <span className="ai-pill" tabIndex={ai.summary ? 0 : undefined}>
      <Chip tone={look.tone} icon={look.icon}>
        AI: {parts.join(", ")}
      </Chip>
    </span>
  );
  return (
    <div className="ai-line">
      {ai.summary ? (
        <Tip label={ai.summary} side="bottom" wrap>
          {pill}
        </Tip>
      ) : (
        pill
      )}
      {ai.used_images ? (
        <Tip label="The AI looked at the images too" side="bottom">
          <span className="ai-pill" tabIndex={0}>
            <Chip icon={Images}>Images checked</Chip>
          </span>
        </Tip>
      ) : null}
      {ai.judged_at ? <span className="ai-when">Checked {when(ai.judged_at)}</span> : null}
    </div>
  );
}
