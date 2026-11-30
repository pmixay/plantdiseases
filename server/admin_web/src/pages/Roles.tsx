import { useState } from "react";
import { ShieldMinus, ShieldPlus } from "lucide-react";
import type { Go } from "../App";
import * as moderation from "../api/moderation";
import { when, words } from "../lib/format";
import { accessOf } from "../lib/roles";
import { useLoad } from "../lib/useLoad";
import { Button, Field, Select } from "../ui/controls";
import { useFeedback } from "../ui/feedback";
import { Card, Chip, Load, PageHeader, Refresh } from "../ui/layout";
import { Author } from "./shared";

const ADMIN = accessOf([{ role: "admin", scope: "*" }]);
const GRANTABLE = ["moderator", "expert"] as const;

export function RolesPage({ go }: { go: Go }) {
  const { act, busy } = useFeedback();
  const state = useLoad(() => moderation.roleHolders(), []);
  const [token, setToken] = useState("");
  const [role, setRole] = useState<(typeof GRANTABLE)[number]>("moderator");
  const [scope, setScope] = useState("*");
  const ready = token.trim().length === 32;

  const change = (grant: boolean) =>
    act(() => moderation.changeRole({ author_token: token.trim(), role, scope: scope.trim() || "*", grant }), {
      after: state.reload,
      confirm: grant
        ? undefined
        : { title: `Revoke ${role} from this member?`, text: "It stops working within a minute.", confirmLabel: "Revoke", danger: true },
    });

  return (
    <>
      <PageHeader title="Roles" subtitle="Who holds a staff role. The admin role is granted on the server only.">
        <Refresh loading={state.loading} onClick={state.reload} />
      </PageHeader>
      <div className="stack">
        <Card title="Grant or revoke">
          <div className="form">
            <div className="form-row">
              <Field label="Author token" grow>
                <input className="input input-token" value={token} spellCheck={false} autoComplete="off" onChange={(event) => setToken(event.target.value)} />
              </Field>
              <Field label="Role">
                <Select value={role} options={GRANTABLE} onChange={setRole} labelOf={words} />
              </Field>
              <Field label="Scope (* or a space)">
                <input className="input input-scope" value={scope} maxLength={32} onChange={(event) => setScope(event.target.value)} />
              </Field>
            </div>
            <div className="form-row">
              <Button icon={ShieldPlus} tone="primary" disabled={busy || !ready} onClick={() => change(true)}>
                Grant
              </Button>
              <Button icon={ShieldMinus} tone="danger" disabled={busy || !ready} onClick={() => change(false)}>
                Revoke
              </Button>
            </div>
          </div>
        </Card>
        <Load state={state}>
          {(holders) => (
            <div className="table-wrap">
              <table className="table">
                <thead>
                  <tr>
                    <th>Member</th>
                    <th>Role</th>
                    <th>Scope</th>
                    <th>Granted</th>
                  </tr>
                </thead>
                <tbody>
                  {holders.items.map((item, index) => (
                    <tr key={index}>
                      <td>
                        <Author author={item} access={ADMIN} go={go} />
                      </td>
                      <td>
                        <Chip tone={item.role === "admin" ? "green" : "plain"}>{words(item.role)}</Chip>
                      </td>
                      <td>{item.scope === "*" ? "Whole forum" : item.scope}</td>
                      <td className="nowrap">{when(item.granted_at)}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </Load>
      </div>
    </>
  );
}
