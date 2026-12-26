import { useState } from "react";
import { ArrowLeft, BadgeCheck, BadgeX, Ban, Bot, DatabaseZap, Flag, RotateCcw, Trash2 } from "lucide-react";
import type { Go } from "../App";
import { mediaUrl } from "../api/http";
import * as moderation from "../api/moderation";
import type { ModAnswer, ModPost, PostAction } from "../api/types";
import { when, words } from "../lib/format";
import type { Access } from "../lib/roles";
import { useLoad } from "../lib/useLoad";
import { Button, Field, IconButton, Select } from "../ui/controls";
import { useFeedback } from "../ui/feedback";
import { Card, Chip, Load, PageHeader, Refresh } from "../ui/layout";
import { Author, ReasonSelect, type Reason } from "./shared";

const POST_ACTIONS: readonly PostAction[] = ["remove", "restore", "lock", "unlock", "pin", "unpin", "move"];

interface Props {
  postId: string;
  access: Access;
  go: Go;
  onBack: () => void;
}

export function PostReviewPage({ postId, access, go, onBack }: Props) {
  const state = useLoad(
    async () => {
      const [post, spaces] = await Promise.all([
        moderation.post(postId),
        moderation.spaces().catch(() => ({ items: [] })),
      ]);
      return { post, slugs: spaces.items.map((space) => space.slug) };
    },
    [postId],
  );
  return (
    <>
      <PageHeader title="Post review">
        <IconButton icon={ArrowLeft} label="Back to the queue" side="left" onClick={onBack} />
        <Refresh loading={state.loading} onClick={state.reload} />
      </PageHeader>
      <Load state={state}>
        {({ post, slugs }) => (
          <div className="stack">
            <PostCard post={post} slugs={slugs} access={access} go={go} reload={state.reload} />
            <h2 className="section-title">Answers ({(post.answers ?? []).length})</h2>
            {(post.answers ?? []).map((answer) => (
              <AnswerCard key={answer.id} answer={answer} space={post.space} access={access} go={go} reload={state.reload} />
            ))}
          </div>
        )}
      </Load>
    </>
  );
}

function PostCard({ post, slugs, access, go, reload }: { post: ModPost; slugs: string[]; access: Access; go: Go; reload: () => void }) {
  const { act, busy } = useFeedback();
  const [action, setAction] = useState<PostAction>("remove");
  const [reason, setReason] = useState<Reason>("");
  const moveTargets = slugs.filter((slug) => access.canModerate(slug));
  const [space, setSpace] = useState(post.space);
  const [note, setNote] = useState("");
  const removed = post.state !== "visible";
  const media = post.media ?? [];
  const reports = post.pending_reports ?? [];
  const target = moveTargets.includes(space) ? space : (moveTargets[0] ?? post.space);

  const needsReason = action === "remove" && !reason;
  const apply = () =>
    act(
      () =>
        moderation.postAction(post.id, {
          action,
          reason_code: reason || null,
          note: note.trim() || null,
          space: action === "move" ? target : null,
        }),
      {
        after: reload,
        confirm:
          action === "remove"
            ? { title: "Remove this post?", text: "Members stop seeing it. The author is told and may appeal.", confirmLabel: "Remove", danger: true }
            : undefined,
      },
    );

  return (
    <Card className={removed ? "item item-removed" : "item"}>
      <div className="item-head">
        <h3 className="post-title">{post.title || "Post"}</h3>
        <span className="item-when">{when(post.created_at)}</span>
      </div>
      <div className="chips">
        {post.kind ? <Chip>{words(post.kind)}</Chip> : null}
        <Chip>{post.space}</Chip>
        <Chip tone={removed ? "warn" : "green"}>{words(post.state)}</Chip>
        {post.locked ? <Chip tone="warn">Locked</Chip> : null}
        {post.pinned ? <Chip tone="green">Pinned</Chip> : null}
        {post.training_consent ? <Chip>Training consent</Chip> : null}
        {post.training_excluded ? <Chip tone="warn">Excluded from training</Chip> : null}
      </div>
      <Author author={post.author} access={access} go={go} />
      <p className="body-text">{post.body || ""}</p>
      {media.length ? (
        <div className="thumbs" aria-label="Photos">
          {media.map((item) => (
            <figure key={item.media_id}>
              <img src={mediaUrl(item.media_id)} alt="" loading="lazy" />
              {access.admin ? (
                <IconButton
                  icon={Ban}
                  label="Ban this image"
                  tone="danger"
                  className="thumb-action"
                  disabled={busy}
                  onClick={() =>
                    act(() => moderation.banImage(item.media_id), {
                      after: reload,
                      confirm: {
                        title: "Ban this image?",
                        text: "It is taken down everywhere and refused as a future upload.",
                        confirmLabel: "Ban image",
                        danger: true,
                      },
                    })
                  }
                />
              ) : null}
            </figure>
          ))}
        </div>
      ) : null}
      {reports.length ? (
        <div className="chips">
          <span className="chips-label">Pending reports</span>
          {reports.map((report, index) => (
            <Chip key={index} tone="bad" icon={Flag}>
              {words(report.reason)} x{report.count}
              {report.on_answer ? ", on an answer" : ""}
            </Chip>
          ))}
        </div>
      ) : null}
      {access.canModerate(post.space) ? (
        <div className="form">
          <div className="form-row">
            <Field label="Action">
              <Select value={action} options={POST_ACTIONS} onChange={setAction} labelOf={words} />
            </Field>
            <Field label="Reason">
              <ReasonSelect value={reason} onChange={setReason} />
            </Field>
            {action === "move" ? (
              <Field label="Move to space">
                <Select value={target} options={moveTargets} onChange={setSpace} />
              </Field>
            ) : null}
          </div>
          <Field label="Note for the log (optional)" grow>
            <textarea className="input" maxLength={1000} rows={2} value={note} onChange={(event) => setNote(event.target.value)} />
          </Field>
          <div className="form-row">
            <Button tone={action === "remove" ? "danger" : "primary"} disabled={busy || needsReason || (action === "move" && !moveTargets.length)} onClick={apply}>
              Apply: {words(action).toLowerCase()}
            </Button>
            {needsReason ? <span className="queue-tools-note">Choose a reason to remove the post.</span> : null}
            {access.admin && !post.training_excluded ? (
              <Button
                icon={DatabaseZap}
                disabled={busy}
                onClick={() =>
                  act(() => moderation.excludeFromTraining(post.id), {
                    after: reload,
                    confirm: {
                      title: "Exclude this post from training?",
                      text: "Its photos and labels are left out of every future training export.",
                      confirmLabel: "Exclude",
                      danger: true,
                    },
                  })
                }
              >
                Exclude from training
              </Button>
            ) : null}
          </div>
        </div>
      ) : null}
    </Card>
  );
}

function AnswerCard({ answer, space, access, go, reload }: { answer: ModAnswer; space: string; access: Access; go: Go; reload: () => void }) {
  const { act, busy } = useFeedback();
  const [reason, setReason] = useState<Reason>("");
  const removed = answer.state !== "visible";
  const canModerate = !answer.is_ai && access.canModerate(space);
  const canVerify = !answer.is_ai && access.canVerify(space);
  return (
    <Card className={removed ? "item item-removed" : "item"}>
      <div className="item-head">
        {answer.is_ai ? (
          <Chip tone="green" icon={Bot}>
            AI answer
          </Chip>
        ) : (
          <Author author={answer.author} access={access} go={go} />
        )}
        <Chip tone={removed ? "warn" : "green"}>{words(answer.state)}</Chip>
        {answer.diagnosis ? <Chip>{words(answer.diagnosis)}</Chip> : null}
        {answer.verified ? (
          <Chip tone="green" icon={BadgeCheck}>
            Verified
          </Chip>
        ) : null}
        <span className="item-when">{when(answer.created_at)}</span>
      </div>
      <p className="body-text">{answer.body || ""}</p>
      {canModerate || canVerify ? (
        <div className="item-actions">
          <span className="spacer" />
          {canVerify ? (
            <IconButton
              icon={answer.verified ? BadgeX : BadgeCheck}
              label={answer.verified ? "Clear verified" : "Mark verified"}
              disabled={busy}
              onClick={() => act(() => moderation.verifyAnswer(answer.id, !answer.verified), { after: reload })}
            />
          ) : null}
          {canModerate && removed ? (
            <IconButton
              icon={RotateCcw}
              label="Restore answer"
              disabled={busy}
              onClick={() => act(() => moderation.restoreAnswer(answer.id), { after: reload })}
            />
          ) : null}
          {canModerate && !removed ? (
            <>
              <ReasonSelect value={reason} onChange={setReason} emptyLabel="Choose a reason" />
              <IconButton
                icon={Trash2}
                label={reason ? "Remove answer" : "Choose a reason to remove"}
                tone="danger"
                side="left"
                disabled={busy || !reason}
                onClick={() =>
                  act(() => moderation.removeAnswer(answer.id, reason), {
                    after: reload,
                    confirm: {
                      title: "Remove this answer?",
                      text: `Reason: ${words(reason)}. The author is told and may appeal.`,
                      confirmLabel: "Remove",
                      danger: true,
                    },
                  })
                }
              />
            </>
          ) : null}
        </div>
      ) : null}
    </Card>
  );
}
