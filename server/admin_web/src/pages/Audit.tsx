import { useState } from "react";
import { ChevronsLeft, ScrollText } from "lucide-react";
import type { Go } from "../App";
import * as moderation from "../api/moderation";
import { when, words } from "../lib/format";
import type { Access } from "../lib/roles";
import { useLoad } from "../lib/useLoad";
import { Button, IconButton } from "../ui/controls";
import { Chip, EmptyState, Load, PageHeader, Refresh } from "../ui/layout";
import { Author, OpenPost } from "./shared";

export function AuditPage({ access, go }: { access: Access; go: Go }) {
  const [before, setBefore] = useState<number | string | null>(null);
  const state = useLoad(() => moderation.audit(before), [before]);
  return (
    <>
      <PageHeader title="Audit log" subtitle="Every moderation action, newest first.">
        {before !== null ? <IconButton icon={ChevronsLeft} label="Back to the newest" side="left" onClick={() => setBefore(null)} /> : null}
        <Refresh loading={state.loading} onClick={state.reload} />
      </PageHeader>
      <Load state={state}>
        {(audit) =>
          audit.items.length ? (
            <>
              <div className="table-wrap">
                <table className="table">
                  <thead>
                    <tr>
                      <th>When</th>
                      <th>Action</th>
                      <th>Target</th>
                      <th>By</th>
                      <th>Member</th>
                      <th>Note</th>
                    </tr>
                  </thead>
                  <tbody>
                    {audit.items.map((item, index) => (
                      <tr key={item.action_id ?? index}>
                        <td className="nowrap">{when(item.created_at)}</td>
                        <td>
                          <b>{words(item.action)}</b>
                          {item.reason_code ? <Chip>{words(item.reason_code)}</Chip> : null}
                        </td>
                        <td>
                          <span className="cell-row">
                            {words(item.target_type)}
                            <OpenPost postId={item.post_id} go={go} />
                          </span>
                        </td>
                        <td>{item.automatic ? <Chip tone="off">Automatic</Chip> : <code className="token">{item.moderator_token ?? ""}</code>}</td>
                        <td>
                          {item.target_token ? <Author author={{ nickname: "Member", author_token: item.target_token }} access={access} go={go} /> : null}
                        </td>
                        <td className="pre">{item.note ?? ""}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
              {audit.next_before != null ? (
                <div className="pager">
                  <Button onClick={() => setBefore(audit.next_before ?? null)}>Older entries</Button>
                </div>
              ) : null}
            </>
          ) : (
            <EmptyState icon={ScrollText} title="Nothing here" text="No moderation actions are recorded yet." />
          )
        }
      </Load>
    </>
  );
}
