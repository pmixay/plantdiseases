import { useState } from "react";
import { ImageOff, Search, Snowflake, SunSnow, UserSearch } from "lucide-react";
import * as moderation from "../api/moderation";
import type { ActorSummary, SanctionKind } from "../api/types";
import { count, when, words } from "../lib/format";
import type { Access } from "../lib/roles";
import { useLoad } from "../lib/useLoad";
import { StatTile } from "../charts";
import { Button, Field, Select } from "../ui/controls";
import { useFeedback } from "../ui/feedback";
import { Card, Chip, EmptyState, Load, PageHeader, Refresh } from "../ui/layout";
import { ReasonSelect, type Reason } from "./shared";

interface Props {
  access: Access;
  token: string;
  onToken: (token: string) => void;
}

export function MemberPage({ access, token, onToken }: Props) {
  const [draft, setDraft] = useState(token);
  return (
    <>
      <PageHeader title="Member" subtitle="Look a member up by the author token shown on their posts." />
      <form
        className="form-row lookup"
        onSubmit={(event) => {
          event.preventDefault();
          onToken(draft.trim());
        }}
      >
        <input
          className="input input-token"
          value={draft}
          placeholder="Author token"
          aria-label="Author token"
          spellCheck={false}
          autoComplete="off"
          onChange={(event) => setDraft(event.target.value)}
        />
        <Button icon={Search} tone="primary" type="submit" disabled={!draft.trim()}>
          Look up
        </Button>
      </form>
      {token ? (
        <MemberLoader key={token} token={token} access={access} />
      ) : (
        <EmptyState icon={UserSearch} title="No member selected" text="Paste an author token, or open a member from a queue or a post." />
      )}
    </>
  );
}

function MemberLoader({ token, access }: { token: string; access: Access }) {
  const state = useLoad(() => moderation.actor(token), [token]);
  return <Load state={state}>{(actor) => <MemberCard actor={actor} access={access} reload={state.reload} loading={state.loading} />}</Load>;
}

const MUTE_HOURS = ["24", "168"] as const;
type MuteHours = (typeof MUTE_HOURS)[number];

function MemberCard({ actor, access, reload, loading }: { actor: ActorSummary; access: Access; reload: () => void; loading: boolean }) {
  const { act, busy } = useFeedback();
  const token = actor.author_token;
  // Ban and unban are the admin's; warn and mute need a forum-wide moderator.
  const kinds: SanctionKind[] = access.admin ? ["warn", "mute", "unmute", "ban", "unban"] : ["warn", "mute", "unmute"];
  const [kind, setKind] = useState<SanctionKind>("warn");
  const [hours, setHours] = useState<MuteHours>("24");
  const [reason, setReason] = useState<Reason>("");
  const [note, setNote] = useState("");
  const [banAvatar, setBanAvatar] = useState(true);
  const active = actor.active_sanction;
  const history = actor.sanctions ?? [];
  const lifts = kind === "unmute" || kind === "unban";
  const needsReason = !lifts && !reason;

  return (
    <div className="stack">
      <Card>
        <div className="item-head">
          <h3 className="post-title">{actor.nickname || "Member"}</h3>
          {active ? (
            <Chip tone="bad">
              {words(active.kind)}
              {active.until ? " until " + when(active.until) : ""}
            </Chip>
          ) : (
            <Chip tone="green">No active sanction</Chip>
          )}
          <span className="spacer" />
          <Refresh loading={loading} onClick={reload} />
        </div>
        <code className="token">{token}</code>
        <div className="tiles tiles-4">
          <StatTile label="Posts" value={count(actor.posts)} />
          <StatTile label="Posts removed" value={count(actor.posts_removed)} />
          <StatTile label="Answers" value={count(actor.answers)} />
          <StatTile label="Answers removed" value={count(actor.answers_removed)} />
        </div>
        {history.length ? (
          <>
            <h4 className="sub-title">Sanction history</h4>
            <ul className="timeline">
              {history.map((item, index) => (
                <li key={index}>
                  <b>{words(item.kind)}</b>
                  {item.reason_code ? <Chip>{words(item.reason_code)}</Chip> : null}
                  {item.revoked ? <Chip tone="off">Revoked</Chip> : null}
                  <span className="item-when">{when(item.created_at)}</span>
                </li>
              ))}
            </ul>
          </>
        ) : null}
      </Card>

      {access.globalModerator ? (
        <Card title="Sanction">
          <div className="form">
            <div className="form-row">
              <Field label="Sanction">
                <Select value={kinds.includes(kind) ? kind : "warn"} options={kinds} onChange={setKind} labelOf={words} />
              </Field>
              {kind === "mute" ? (
                <Field label="Hours">
                  <Select<MuteHours> value={hours} options={MUTE_HOURS} onChange={setHours} labelOf={(value) => (value === "24" ? "24 hours" : "7 days")} />
                </Field>
              ) : null}
              <Field label="Reason">
                <ReasonSelect value={reason} onChange={setReason} />
              </Field>
            </div>
            <Field label="Note for the log (optional)" grow>
              <textarea className="input" maxLength={1000} rows={2} value={note} onChange={(event) => setNote(event.target.value)} />
            </Field>
            <div className="form-row">
              <Button
                tone={lifts ? "primary" : "danger"}
                disabled={busy || needsReason}
                onClick={() =>
                  act(
                    () =>
                      moderation.sanction(token, {
                        kind,
                        reason_code: reason || null,
                        hours: kind === "mute" ? Number(hours) : null,
                        note: note.trim() || null,
                      }),
                    {
                      after: reload,
                      confirm: {
                        title: `Apply "${words(kind).toLowerCase()}" to this member?`,
                        text: lifts ? undefined : "The member is told and may appeal.",
                        confirmLabel: words(kind),
                        danger: !lifts,
                      },
                    },
                  )
                }
              >
                Apply: {words(kind).toLowerCase()}
              </Button>
              {needsReason ? <span className="queue-tools-note">Choose a reason for this sanction.</span> : null}
            </div>
          </div>
        </Card>
      ) : null}

      {access.globalModerator ? (
        <Card title="Profile photo">
          <div className="form-row">
            <Button
              icon={ImageOff}
              tone="danger"
              disabled={busy}
              onClick={() =>
                act(() => moderation.removeAvatar(token, banAvatar), {
                  after: reload,
                  confirm: {
                    title: "Remove the profile photo?",
                    text: banAvatar ? "The same picture is also refused as a future upload." : undefined,
                    confirmLabel: "Remove photo",
                    danger: true,
                  },
                })
              }
            >
              Remove profile photo
            </Button>
            <label className="check">
              <input type="checkbox" checked={banAvatar} onChange={(event) => setBanAvatar(event.target.checked)} />
              <span>Also refuse the same picture later</span>
            </label>
          </div>
        </Card>
      ) : null}

      {access.admin ? (
        <Card title="Achievement discount">
          <div className="form-row">
            <Button
              icon={Snowflake}
              disabled={busy}
              onClick={() =>
                act(() => moderation.setDiscountFrozen(token, true), {
                  after: reload,
                  confirm: { title: "Freeze this member's discount?", confirmLabel: "Freeze", danger: true },
                })
              }
            >
              Freeze discount
            </Button>
            <Button icon={SunSnow} disabled={busy} onClick={() => act(() => moderation.setDiscountFrozen(token, false), { after: reload })}>
              Clear the freeze
            </Button>
          </div>
        </Card>
      ) : null}
    </div>
  );
}
