import { useState, type ReactNode } from "react";
import { CalendarPlus, CreditCard, Gift, Search, UserRound, UserSearch, XCircle } from "lucide-react";
import * as ops from "../api/ops";
import type { GrantPlan, PlanGrant, PlanGrantItem, PlanMemberReply, PlanSource, PlanTarget, SubscriptionsReply } from "../api/types";
import { count, when, words } from "../lib/format";
import { useLoad } from "../lib/useLoad";
import { StatTile } from "../charts";
import { Button, Field, IconButton, Segmented } from "../ui/controls";
import { useFeedback } from "../ui/feedback";
import { Card, Chip, EmptyState, KeyValues, Load, PageHeader, Refresh } from "../ui/layout";

const PLANS: readonly GrantPlan[] = ["plus", "pro"];
const LOOKUP_BY = ["nickname", "author_token"] as const;
type LookupBy = (typeof LOOKUP_BY)[number];
const LENGTHS = ["days", "until"] as const;
type Length = (typeof LENGTHS)[number];
const MAX_DAYS = 730;
const NOTE_MAX = 500;
const DAY_MS = 86_400_000;

const SOURCE_LABEL: Record<PlanSource, string> = {
  free: "Free",
  rustore: "Store purchase",
  yookassa: "YooKassa",
  staff_grant: "Staff grant",
};

/** What the table asks the member card to start with. */
interface Intent {
  target: PlanTarget;
  mode: "grant" | "extend" | "revoke";
  plan?: GrantPlan;
  expiresAt?: string;
}

function sameTarget(first: PlanTarget, second: PlanTarget): boolean {
  return (first.nickname ?? "") === (second.nickname ?? "") && (first.author_token ?? "") === (second.author_token ?? "");
}

/** A caption over a control that is not a form input (a label would click it). */
function Group({ label, children }: { label: string; children: ReactNode }) {
  return (
    <div className="field">
      <span className="field-label">{label}</span>
      {children}
    </div>
  );
}

function isoDay(ms: number): string {
  return new Date(ms).toISOString().slice(0, 10);
}

function reasonText(reason: string | null | undefined): string {
  return reason === "account_service_unconfigured"
    ? "The account service is not set up on this server."
    : "The account service did not answer.";
}

export function SubscriptionsPage() {
  const subs = useLoad(() => ops.subscriptions(), []);
  const grants = useLoad(() => ops.planGrants(), []);
  const [intent, setIntent] = useState<Intent | null>(null);
  const [intentId, setIntentId] = useState(0);

  const open = (next: Intent) => {
    setIntent(next);
    setIntentId((value) => value + 1);
    window.scrollTo(0, 0);
  };
  const reload = () => {
    subs.reload();
    grants.reload();
  };

  return (
    <>
      <PageHeader title="Subscriptions" subtitle="Store purchases at a glance, and Plus or Pro given to a member by hand. A staff grant counts for quotas like a purchase.">
        <Refresh loading={subs.loading || grants.loading} onClick={reload} />
      </PageHeader>
      <div className="stack">
        <Counters subs={subs.data} subsError={subs.error} grants={grants.data?.available ? grants.data.items.length : null} />
        <Lookup key={intentId} intent={intent} onChanged={grants.reload} />
        <Card title="Active staff grants" icon={Gift}>
          <Load state={grants}>
            {(reply) =>
              !reply.available ? (
                <p className="card-note">{reasonText(reply.reason)}</p>
              ) : reply.items.length ? (
                <GrantsTable items={reply.items} onOpen={open} />
              ) : (
                <EmptyState icon={Gift} title="No staff grants" text="Plans given by hand show here until they end." />
              )
            }
          </Load>
        </Card>
      </div>
    </>
  );
}

function Counters({ subs, subsError, grants }: { subs: SubscriptionsReply | null; subsError: string | null; grants: number | null }) {
  const active = subs?.by_state.find((item) => item.state === "active")?.n;
  const ready = subs !== null && subs.available;
  return (
    <div className="tiles">
      <StatTile
        icon={CreditCard}
        label="Store purchases"
        value={ready ? count(subs.total) : "-"}
        hint={subsError ? "Not loaded" : subs && !subs.available ? "The account service did not answer" : undefined}
      />
      <StatTile label="Active purchases" value={ready ? count(active ?? 0) : "-"} />
      <StatTile label="Billing" value={ready ? (subs.billing_enabled ? "On" : "Off") : "-"} hint={ready && !subs.billing_enabled ? "Payments in the app are closed" : undefined} />
      <StatTile icon={Gift} label="Staff grants" value={grants === null ? "-" : count(grants)} hint="Active now" />
    </div>
  );
}

function GrantsTable({ items, onOpen }: { items: PlanGrantItem[]; onOpen: (intent: Intent) => void }) {
  const targetOf = (item: PlanGrantItem): PlanTarget =>
    item.nickname ? { nickname: item.nickname } : { author_token: item.author_token ?? "" };
  return (
    <div className="table-wrap">
      <table className="table">
        <thead>
          <tr>
            <th>Member</th>
            <th>Plan</th>
            <th>Ends</th>
            <th>Granted by</th>
            <th>Granted</th>
            <th>Note</th>
            <th aria-label="Actions" />
          </tr>
        </thead>
        <tbody>
          {items.map((item, index) => (
            <tr key={(item.author_token ?? "") + index}>
              <td>
                <span className="author">
                  <UserRound size={15} aria-hidden="true" />
                  <span className="author-name">{item.nickname || "Member"}</span>
                </span>
              </td>
              <td>
                <Chip tone="green">{words(item.plan)}</Chip>
              </td>
              <td className="nowrap">{when(item.expires_at)}</td>
              <td>{item.granted_by?.nickname ?? ""}</td>
              <td className="nowrap">{when(item.granted_at)}</td>
              <td className="pre">{item.note}</td>
              <td className="nowrap">
                <IconButton icon={UserSearch} label="Open member" onClick={() => onOpen({ target: targetOf(item), mode: "grant" })} />
                <IconButton
                  icon={CalendarPlus}
                  label="Extend by 30 days"
                  onClick={() =>
                    onOpen({
                      target: targetOf(item),
                      mode: "extend",
                      plan: item.plan,
                      expiresAt: item.expires_at,
                    })
                  }
                />
                <IconButton icon={XCircle} label="Revoke" tone="danger" onClick={() => onOpen({ target: targetOf(item), mode: "revoke" })} />
              </td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

function Lookup({ intent, onChanged }: { intent: Intent | null; onChanged: () => void }) {
  const start = intent?.target;
  const [by, setBy] = useState<LookupBy>(start?.author_token && !start.nickname ? "author_token" : "nickname");
  const [draft, setDraft] = useState(start?.nickname ?? start?.author_token ?? "");
  const [target, setTarget] = useState<PlanTarget | null>(start ?? null);
  const value = draft.trim();
  const ready = by === "author_token" ? value.length === 32 : value.length > 0;
  const key = target ? (target.nickname ?? "") + "|" + (target.author_token ?? "") : "";

  return (
    <Card title="Find a member" icon={UserSearch}>
      <form
        className="form-row lookup"
        onSubmit={(event) => {
          event.preventDefault();
          if (ready) setTarget(by === "nickname" ? { nickname: value } : { author_token: value });
        }}
      >
        <Segmented value={by} options={LOOKUP_BY} onChange={setBy} labelOf={(item) => (item === "nickname" ? "Nickname" : "Author token")} label="Find by" />
        <input
          className={by === "author_token" ? "input input-token" : "input input-scope"}
          value={draft}
          maxLength={by === "author_token" ? 32 : 64}
          placeholder={by === "author_token" ? "Author token" : "Nickname"}
          aria-label={by === "author_token" ? "Author token" : "Nickname"}
          spellCheck={false}
          autoComplete="off"
          onChange={(event) => setDraft(event.target.value)}
        />
        <Button icon={Search} tone="primary" type="submit" disabled={!ready}>
          Look up
        </Button>
      </form>
      {target ? (
        <MemberLoader key={key} target={target} intent={intent && sameTarget(intent.target, target) ? intent : null} onChanged={onChanged} />
      ) : (
        <EmptyState icon={UserSearch} title="No member selected" text="Find a member by nickname or author token, or open one from the table below." />
      )}
    </Card>
  );
}

function MemberLoader({ target, intent, onChanged }: { target: PlanTarget; intent: Intent | null; onChanged: () => void }) {
  const state = useLoad(() => ops.planMember(target), [target]);
  return (
    <Load state={state}>
      {(reply) =>
        reply.available ? (
          <MemberPlan reply={reply} target={target} intent={intent} loading={state.loading} reload={state.reload} onChanged={onChanged} />
        ) : (
          <p className="card-note">{reasonText(reply.reason)}</p>
        )
      }
    </Load>
  );
}

function GrantLine({ grant }: { grant: PlanGrant }) {
  return (
    <li>
      <b>{words(grant.plan)}</b>
      {grant.active ? <Chip tone="green">Active</Chip> : grant.revoked_at ? <Chip tone="off">Ended by staff</Chip> : <Chip tone="off">Ended</Chip>}
      <span>
        {when(grant.granted_at)} to {when(grant.revoked_at && !grant.active ? grant.revoked_at : grant.expires_at)}
      </span>
      {grant.granted_by?.nickname ? <span>by {grant.granted_by.nickname}</span> : null}
      <span className="pre">{grant.note}</span>
      {grant.revoke_note ? <span className="pre">Ended: {grant.revoke_note}</span> : null}
    </li>
  );
}

interface MemberProps {
  reply: PlanMemberReply;
  target: PlanTarget;
  intent: Intent | null;
  loading: boolean;
  reload: () => void;
  onChanged: () => void;
}

function MemberPlan({ reply, target, intent, loading, reload, onChanged }: MemberProps) {
  const { act, busy } = useFeedback();
  const grant = reply.grant ?? null;
  const today = Date.now();
  const extendFrom = intent?.mode === "extend" && intent.expiresAt ? Date.parse(intent.expiresAt) : NaN;
  const firstDate = Number.isNaN(extendFrom) ? today + 30 * DAY_MS : Math.max(today, extendFrom) + 30 * DAY_MS;
  const [plan, setPlan] = useState<GrantPlan>(intent?.plan ?? grant?.plan ?? "plus");
  const [length, setLength] = useState<Length>(intent?.mode === "extend" ? "until" : "days");
  const [days, setDays] = useState("30");
  const [date, setDate] = useState(isoDay(Math.min(firstDate, today + (MAX_DAYS - 1) * DAY_MS)));
  const [note, setNote] = useState("");
  const dayCount = Number(days);
  const daysOk = Number.isInteger(dayCount) && dayCount >= 1 && dayCount <= MAX_DAYS;
  const dateOk = /^\d{4}-\d{2}-\d{2}$/.test(date) && date >= isoDay(today) && date <= isoDay(today + (MAX_DAYS - 1) * DAY_MS);
  const noteOk = note.trim().length > 0;
  const lengthOk = length === "days" ? daysOk : dateOk;
  const purchase = reply.purchase;
  const source = reply.source ?? "free";

  const after = () => {
    setNote("");
    reload();
    onChanged();
  };

  const give = () =>
    act(
      () =>
        ops.grantPlan({
          ...target,
          plan,
          ...(length === "days" ? { days: dayCount } : { expires_at: date + "T23:59:59Z" }),
          note: note.trim(),
        }),
      {
        after,
        confirm: grant?.active
          ? {
              title: `Replace the current ${words(grant.plan)} grant?`,
              text: "The member keeps one staff grant: the new plan and end date take its place now.",
              confirmLabel: "Replace",
            }
          : undefined,
      },
    );

  const revoke = () =>
    act(() => ops.revokePlan({ ...target, note: note.trim() }), {
      after,
      confirm: {
        title: "Revoke this staff grant?",
        text: "The member goes back to the plan their purchases give, usually Free. Store purchases are not touched.",
        confirmLabel: "Revoke",
        danger: true,
      },
    });

  return (
    <div className="stack">
      <div className="item-head">
        <h3 className="post-title">{reply.member?.nickname || "Member"}</h3>
        <Chip tone={reply.plan === "free" ? "off" : "green"}>{words(reply.plan ?? "free")}</Chip>
        <Chip>{SOURCE_LABEL[source]}</Chip>
        <span className="spacer" />
        <Refresh loading={loading} onClick={reload} />
      </div>
      {reply.member?.author_token ? <code className="token">{reply.member.author_token}</code> : null}
      <KeyValues
        rows={[
          ["Plan now", words(reply.plan ?? "free")],
          ["Comes from", SOURCE_LABEL[source]],
          ["Valid until", reply.valid_until ? when(reply.valid_until) : "No end"],
          [
            "Store purchase",
            purchase && purchase.plan !== "free"
              ? `${words(purchase.plan)}, ${words(purchase.status)}${purchase.valid_until ? ", until " + when(purchase.valid_until) : ""}`
              : purchase && purchase.status !== "none"
                ? words(purchase.status)
                : "None",
          ],
          [
            "Staff grant",
            grant ? `${words(grant.plan)} until ${when(grant.expires_at)}${grant.granted_by?.nickname ? ", by " + grant.granted_by.nickname : ""}` : "None",
          ],
        ]}
      />
      <div className="form">
        <div className="form-row">
          <Group label="Plan">
            <Segmented value={plan} options={PLANS} onChange={setPlan} labelOf={words} label="Plan" />
          </Group>
          <Group label="Length">
            <Segmented value={length} options={LENGTHS} onChange={setLength} labelOf={(item) => (item === "days" ? "Days" : "Until a date")} label="Length" />
          </Group>
          {length === "days" ? (
            <Field label={`Days (1 to ${MAX_DAYS})`}>
              <input
                className="input input-days"
                type="number"
                min={1}
                max={MAX_DAYS}
                step={1}
                value={days}
                onChange={(event) => setDays(event.target.value)}
              />
            </Field>
          ) : (
            <Field label="Until the end of (UTC)">
              <input
                className="input input-date"
                type="date"
                min={isoDay(today)}
                max={isoDay(today + (MAX_DAYS - 1) * DAY_MS)}
                value={date}
                onChange={(event) => setDate(event.target.value)}
              />
            </Field>
          )}
        </div>
        <Field label="Note for the audit log (required)" grow>
          <textarea className="input" maxLength={NOTE_MAX} rows={2} value={note} autoFocus={intent?.mode === "revoke"} onChange={(event) => setNote(event.target.value)} />
        </Field>
        <div className="form-row">
          <Button icon={Gift} tone="primary" disabled={busy || !noteOk || !lengthOk} onClick={give}>
            {grant?.active ? "Replace grant" : "Grant " + words(plan)}
          </Button>
          {grant?.active ? (
            <Button icon={XCircle} tone="danger" disabled={busy || !noteOk} onClick={revoke}>
              Revoke grant
            </Button>
          ) : null}
        </div>
      </div>
      {reply.history?.length ? (
        <>
          <h4 className="sub-title">Staff grant history</h4>
          <ul className="timeline">
            {reply.history.map((item, index) => (
              <GrantLine key={index} grant={item} />
            ))}
          </ul>
        </>
      ) : null}
    </div>
  );
}
