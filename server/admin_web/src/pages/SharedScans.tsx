import { useState } from "react";
import { BellOff, Flag, History, Images, Inbox, Search, Trash2 } from "lucide-react";
import * as moderation from "../api/moderation";
import type { SharedScan } from "../api/types";
import { percent, when, words } from "../lib/format";
import { useLoad } from "../lib/useLoad";
import { Button, Field, Tabs, type TabItem } from "../ui/controls";
import { useFeedback } from "../ui/feedback";
import { Chip, EmptyState, Load, PageHeader, Refresh } from "../ui/layout";

type View = "reported" | "recent";

const VIEWS: TabItem<View>[] = [
  { key: "reported", label: "Reported", icon: Flag },
  { key: "recent", label: "Recent", icon: History },
];

const MIN_REASON = 3;

/** Shared community scans: take one down, or close the reports older app versions filed. */
export function SharedScansPage() {
  const [view, setView] = useState<View>("reported");
  const [before, setBefore] = useState<number | null>(null);
  const [search, setSearch] = useState("");
  const [query, setQuery] = useState("");
  const state = useLoad(
    () => (view === "reported" ? moderation.reportedScans() : moderation.sharedScans(before, query)),
    [view, before, query],
  );
  const switchView = (next: View) => {
    setView(next);
    setBefore(null);
  };
  return (
    <>
      <PageHeader title="Shared scans" subtitle="Scans on the community map. They show no author; remove one that should not be there.">
        <Refresh loading={state.loading} onClick={state.reload} />
      </PageHeader>
      <Tabs items={VIEWS} value={view} onChange={switchView} label="Shared scans" />
      {view === "reported" ? (
        <div className="queue-tools">
          <span className="queue-tools-note">Reports filed by older app versions. The current app has no report button on a scan.</span>
        </div>
      ) : (
        <form
          className="form-row queue-tools"
          onSubmit={(event) => {
            event.preventDefault();
            setBefore(null);
            setQuery(search);
          }}
        >
          <Field label="Find by public id">
            <input className="input" maxLength={32} value={search} onChange={(event) => setSearch(event.target.value)} />
          </Field>
          <Button icon={Search} onClick={() => { setBefore(null); setQuery(search); }}>
            Find
          </Button>
          {query ? (
            <Button
              onClick={() => {
                setSearch("");
                setQuery("");
                setBefore(null);
              }}
            >
              Clear
            </Button>
          ) : null}
        </form>
      )}
      <Load state={state}>
        {(reply) =>
          reply.items.length ? (
            <>
              <div className="scan-grid">
                {reply.items.map((scan) => (
                  <ScanCard key={scan.public_id} scan={scan} reload={state.reload} />
                ))}
              </div>
              {view === "recent" && (reply.next_before != null || before !== null) ? (
                <div className="pager">
                  {before !== null ? <Button onClick={() => setBefore(null)}>Newest</Button> : null}
                  {reply.next_before != null ? <Button onClick={() => setBefore(reply.next_before ?? null)}>Older scans</Button> : null}
                </div>
              ) : null}
            </>
          ) : view === "reported" ? (
            <EmptyState icon={Inbox} title="Nothing here" text="No scan has a pending report." />
          ) : (
            <EmptyState icon={Images} title="No scans" text={query ? "No shared scan has this public id." : "Nothing has been shared yet."} />
          )
        }
      </Load>
    </>
  );
}

function ScanCard({ scan, reload }: { scan: SharedScan; reload: () => void }) {
  const { act, busy } = useFeedback();
  const [reason, setReason] = useState("");
  const reports = scan.reports;
  const place = [scan.city, scan.country].filter(Boolean).join(", ");
  const clean = reason.trim();
  const gone = scan.created_at === null && scan.disease === null;
  return (
    <article className={reports ? "card item scan-card item-removed" : "card item scan-card"}>
      <div className="item-head">
        <h3>{words(scan.disease) || "Scan already removed"}</h3>
        {reports ? (
          <Chip tone="bad" icon={Flag}>
            {reports.count} {reports.count === 1 ? "report" : "reports"}
          </Chip>
        ) : null}
        {scan.created_at ? <span className="item-when">{when(scan.created_at)}</span> : null}
      </div>
      <div className="scan-body">
        {scan.thumb ? (
          <img className="scan-thumb" src={`/api/community/thumb/${encodeURIComponent(scan.thumb)}`} alt="Shared scan" loading="lazy" />
        ) : (
          <div className="scan-thumb scan-thumb-empty">No photo</div>
        )}
        <div className="scan-facts">
          {scan.species ? <span>{scan.species}</span> : null}
          {scan.confidence != null ? <span>Confidence {percent(scan.confidence, 1)}</span> : null}
          {place ? <span>{place}</span> : null}
          <span className="scan-id">{scan.public_id}</span>
        </div>
      </div>
      {reports ? (
        <div className="item-head">
          {Object.entries(reports.categories).map(([category, n]) => (
            <Chip key={category}>
              {words(category)}: {n}
            </Chip>
          ))}
          <span className="item-when">First reported {when(reports.first_reported_at)}</span>
        </div>
      ) : null}
      <div className="form">
        <Field label="Reason for the log (required to remove)" grow>
          <input className="input" maxLength={200} value={reason} onChange={(event) => setReason(event.target.value)} />
        </Field>
        <div className="item-actions">
          {reports ? (
            <Button
              icon={BellOff}
              disabled={busy}
              onClick={() =>
                act(
                  async () => {
                    for (const reportId of reports.report_ids) await moderation.dismissScanReport(reportId);
                  },
                  { after: reload },
                )
              }
            >
              Keep and close reports
            </Button>
          ) : null}
          <span className="spacer" />
          <Button
            icon={Trash2}
            tone="danger"
            disabled={busy || gone || clean.length < MIN_REASON}
            onClick={() =>
              act(() => moderation.removeScan(scan.public_id, clean), {
                after: reload,
                confirm: {
                  title: "Remove this scan?",
                  text: "It leaves the community map and feeds, its photo is deleted, and its pending reports close.",
                  confirmLabel: "Remove",
                  danger: true,
                },
              })
            }
          >
            Remove scan
          </Button>
        </div>
      </div>
    </article>
  );
}
