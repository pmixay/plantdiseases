import { useMemo, useState } from "react";
import { ArrowDown, ArrowUp, Bug, FilterX, Flame, Layers, Smartphone } from "lucide-react";
import * as ops from "../api/ops";
import type { ErrorFilters, ErrorGroup, ErrorReport, ErrorSummary } from "../api/types";
import { BarList, Donut, LineArea, StackedBars, StatTile, type Series } from "../charts";
import { count, dayLabel, orUnknown, percent } from "../lib/format";
import { useLoad } from "../lib/useLoad";
import { Button, Field, IconButton, Select } from "../ui/controls";
import { Card, Chip, Drawer, EmptyState, ErrorNote, KeyValues, Load, Loading, PageHeader, Refresh } from "../ui/layout";

const RANGES = ["1", "7", "14", "30"] as const;
const PAGE = 50;
const EMPTY: ErrorFilters = { days: 7, stage: "", kind: "", family: "", app_version: "", android_api_bucket: "", fatal: "" };
const BY_DAY: Series[] = [
  { key: "other", label: "Handled errors", tone: "s1" },
  { key: "fatal", label: "Crashes", tone: "bad" },
];

type Picked = { type: "group"; group: ErrorGroup } | { type: "report"; report: ErrorReport };
type SortKey = "n" | "last_day";

const stageKind = (stage: string | null, kind: string | null) => `${orUnknown(stage)}: ${orUnknown(kind)}`;

export function ErrorsPage() {
  const [filters, setFilters] = useState<ErrorFilters>(EMPTY);
  const [picked, setPicked] = useState<Picked | null>(null);
  const set = (patch: Partial<ErrorFilters>) => setFilters((current) => ({ ...current, ...patch }));
  const key = JSON.stringify(filters);
  const options = useLoad(() => ops.errorFilterOptions(filters.days), [filters.days]);
  const summary = useLoad(() => ops.errorSummary(filters), [key]);
  const groups = useLoad(() => ops.errorGroups(filters), [key]);
  const filtered = Object.entries(filters).some(([name, value]) => name !== "days" && value !== "");
  const reload = () => {
    summary.reload();
    groups.reload();
  };

  const choices = (values: string[] | undefined, current: string) => ["", ...new Set([...(values ?? []), ...(current ? [current] : [])])];
  const any = (label: string) => (value: string) => value || label;

  return (
    <>
      <PageHeader title="Errors" subtitle="Error reports sent by the app. Counts are per day and carry no identity.">
        <Refresh loading={summary.loading || groups.loading} onClick={reload} />
      </PageHeader>
      <div className="filters" role="group" aria-label="Filters">
        <Field label="Range">
          <Select
            value={String(filters.days) as (typeof RANGES)[number]}
            options={RANGES}
            onChange={(value) => set({ days: Number(value) })}
            labelOf={(value) => (value === "1" ? "Last day" : `Last ${value} days`)}
          />
        </Field>
        <Field label="Stage">
          <Select value={filters.stage} options={choices(options.data?.stages, filters.stage)} onChange={(stage) => set({ stage })} labelOf={any("All stages")} />
        </Field>
        <Field label="Kind">
          <Select value={filters.kind} options={choices(options.data?.kinds, filters.kind)} onChange={(kind) => set({ kind })} labelOf={any("All kinds")} />
        </Field>
        <Field label="Family">
          <Select value={filters.family} options={choices(options.data?.families, filters.family)} onChange={(family) => set({ family })} labelOf={any("All families")} />
        </Field>
        <Field label="App version">
          <Select
            value={filters.app_version}
            options={choices(options.data?.app_versions, filters.app_version)}
            onChange={(app_version) => set({ app_version })}
            labelOf={any("All versions")}
          />
        </Field>
        <Field label="Android API">
          <Select
            value={filters.android_api_bucket}
            options={choices(options.data?.android_api_buckets, filters.android_api_bucket)}
            onChange={(android_api_bucket) => set({ android_api_bucket })}
            labelOf={any("All API levels")}
          />
        </Field>
        <Field label="Severity">
          <Select<ErrorFilters["fatal"]>
            value={filters.fatal}
            options={["", "true", "false"]}
            onChange={(fatal) => set({ fatal })}
            labelOf={(value) => (value === "" ? "All reports" : value === "true" ? "Crashes only" : "Handled only")}
          />
        </Field>
        {filtered ? <IconButton icon={FilterX} label="Clear filters" onClick={() => setFilters({ ...EMPTY, days: filters.days })} /> : null}
      </div>
      <div className="stack">
        <Load state={summary}>{(data) => <Summary data={data} onFilter={set} />}</Load>
        <Card title="Groups" icon={Layers} className="card-flush">
          <Load state={groups}>{(data) => <GroupsTable groups={data.items} onPick={(group) => setPicked({ type: "group", group })} />}</Load>
        </Card>
        <Reports key={key} filters={filters} onPick={(report) => setPicked({ type: "report", report })} />
      </div>
      {picked ? <Detail picked={picked} days={filters.days} onClose={() => setPicked(null)} /> : null}
    </>
  );
}

function Summary({ data, onFilter }: { data: ErrorSummary; onFilter: (patch: Partial<ErrorFilters>) => void }) {
  const topVersion = [...data.by_version].sort((a, b) => b.n - a.n)[0];
  const topStage = [...data.by_stage_kind].sort((a, b) => b.n - a.n)[0];
  const pick = (field: "app_version" | "android_api_bucket") => (row: { label: string }) => {
    if (row.label !== "unknown") onFilter({ [field]: row.label });
  };
  return (
    <>
      <div className="tiles tiles-4">
        <StatTile accent icon={Bug} label="Reports" value={count(data.total)} hint={`Last ${data.days} ${data.days === 1 ? "day" : "days"}`} spark={data.by_day.map((d) => d.total)} />
        <StatTile
          icon={Flame}
          label="Crashes"
          value={count(data.fatal)}
          hint={`${percent(data.fatal, data.total)} of reports`}
          spark={data.by_day.map((d) => d.fatal)}
          sparkTone="bad"
        />
        <StatTile
          icon={Smartphone}
          label="Top version"
          value={topVersion ? orUnknown(topVersion.app_version) : "-"}
          hint={topVersion ? `${count(topVersion.n)} reports, ${percent(topVersion.n, data.total)}` : undefined}
        />
        <StatTile
          icon={Layers}
          label="Top stage and kind"
          value={topStage ? stageKind(topStage.stage, topStage.kind) : "-"}
          hint={topStage ? `${count(topStage.n)} reports, ${percent(topStage.n, data.total)}` : undefined}
        />
      </div>
      <Card title="Reports per day">
        <StackedBars
          data={data.by_day.map((d) => ({ label: dayLabel(d.day), values: { other: Math.max(0, d.total - d.fatal), fatal: d.fatal } }))}
          series={BY_DAY}
          ariaLabel="Error reports per day, handled errors and crashes"
        />
      </Card>
      <div className="grid-2">
        <Card title="By app version">
          <BarList
            rows={data.by_version.map((r) => ({ label: orUnknown(r.app_version), value: r.n }))}
            ariaLabel="Reports by app version"
            onPick={pick("app_version")}
          />
        </Card>
        <Card title="By stage and kind">
          <BarList rows={data.by_stage_kind.map((r) => ({ label: stageKind(r.stage, r.kind), value: r.n }))} tone="s2" ariaLabel="Reports by stage and kind" />
        </Card>
        <Card title="By Android API">
          <BarList
            rows={data.by_api.map((r) => ({ label: orUnknown(r.android_api_bucket), value: r.n }))}
            tone="s3"
            ariaLabel="Reports by Android API level"
            onPick={pick("android_api_bucket")}
          />
        </Card>
        <Card title="By model family">
          <Donut slices={data.by_family.map((r) => ({ label: orUnknown(r.family), value: r.n }))} ariaLabel="Reports by model family" centerLabel="reports" />
        </Card>
      </div>
    </>
  );
}

function Severity({ fatal }: { fatal: boolean }) {
  return fatal ? (
    <Chip tone="bad" icon={Flame}>
      Crash
    </Chip>
  ) : (
    <Chip>Handled</Chip>
  );
}

function GroupsTable({ groups, onPick }: { groups: ErrorGroup[]; onPick: (group: ErrorGroup) => void }) {
  const [sort, setSort] = useState<{ key: SortKey; down: boolean }>({ key: "n", down: true });
  const sorted = useMemo(() => {
    const list = [...groups];
    list.sort((a, b) => {
      const order = sort.key === "n" ? a.n - b.n : a.last_day.localeCompare(b.last_day);
      return sort.down ? -order : order;
    });
    return list;
  }, [groups, sort]);
  if (!groups.length) return <EmptyState icon={Bug} title="No error reports" text="Nothing matches these filters in this range." />;
  const header = (key: SortKey, label: string) => {
    const active = sort.key === key;
    const Icon = active && !sort.down ? ArrowUp : ArrowDown;
    return (
      <th className="num" aria-sort={active ? (sort.down ? "descending" : "ascending") : "none"}>
        <button type="button" className={active ? "sort active" : "sort"} onClick={() => setSort({ key, down: active ? !sort.down : true })}>
          {label}
          <Icon size={14} aria-hidden="true" />
        </button>
      </th>
    );
  };
  return (
    <div className="table-wrap table-plain">
      <table className="table table-pick">
        <thead>
          <tr>
            <th>Stage and kind</th>
            <th>Severity</th>
            <th>Family</th>
            <th>Version</th>
            <th>Android API</th>
            <th>HTTP</th>
            <th>First seen</th>
            {header("last_day", "Last seen")}
            {header("n", "Reports")}
          </tr>
        </thead>
        <tbody>
          {sorted.map((group, index) => (
            <tr key={index} tabIndex={0} onClick={() => onPick(group)} onKeyDown={(event) => event.key === "Enter" && onPick(group)}>
              <td>
                <b>{stageKind(group.stage, group.kind)}</b>
              </td>
              <td>
                <Severity fatal={group.fatal} />
              </td>
              <td>{orUnknown(group.family)}</td>
              <td>{orUnknown(group.app_version)}</td>
              <td>{orUnknown(group.android_api_bucket)}</td>
              <td>{group.http_status_bucket ?? "-"}</td>
              <td className="nowrap">{dayLabel(group.first_day)}</td>
              <td className="num nowrap">{dayLabel(group.last_day)}</td>
              <td className="num">
                <b>{count(group.n)}</b>
              </td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

function Reports({ filters, onPick }: { filters: ErrorFilters; onPick: (report: ErrorReport) => void }) {
  // Pages are kept as a trail of cursors so "Newer" can step back.
  const [trail, setTrail] = useState<(number | null)[]>([null]);
  const before = trail[trail.length - 1] ?? null;
  const state = useLoad(() => ops.errorReports(filters, PAGE, before), [before]);
  return (
    <Card title="Latest reports" icon={Bug} className="card-flush">
      <Load state={state}>
        {(data) =>
          data.items.length ? (
            <>
              <div className="table-wrap table-plain">
                <table className="table table-pick">
                  <thead>
                    <tr>
                      <th className="num">Report</th>
                      <th>Day</th>
                      <th>Stage and kind</th>
                      <th>Severity</th>
                      <th>Family</th>
                      <th>Version</th>
                      <th>Android API</th>
                      <th>HTTP</th>
                      <th className="num">Steps</th>
                    </tr>
                  </thead>
                  <tbody>
                    {data.items.map((report) => (
                      <tr key={report.id} tabIndex={0} onClick={() => onPick(report)} onKeyDown={(event) => event.key === "Enter" && onPick(report)}>
                        <td className="num">{report.id}</td>
                        <td className="nowrap">{dayLabel(report.created_day)}</td>
                        <td>
                          <b>{stageKind(report.stage, report.kind)}</b>
                        </td>
                        <td>
                          <Severity fatal={report.fatal} />
                        </td>
                        <td>{orUnknown(report.family)}</td>
                        <td>{orUnknown(report.app_version)}</td>
                        <td>{orUnknown(report.android_api_bucket)}</td>
                        <td>{report.http_status_bucket ?? "-"}</td>
                        <td className="num">{report.breadcrumbs.length}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
              {trail.length > 1 || data.next_before_id !== null ? (
                <div className="pager">
                  <Button disabled={trail.length < 2} onClick={() => setTrail(trail.slice(0, -1))}>
                    Newer
                  </Button>
                  <span>Page {trail.length}</span>
                  <Button disabled={data.next_before_id === null} onClick={() => setTrail([...trail, data.next_before_id])}>
                    Older
                  </Button>
                </div>
              ) : null}
            </>
          ) : (
            <EmptyState icon={Bug} title="No error reports" text="Nothing matches these filters in this range." />
          )
        }
      </Load>
    </Card>
  );
}

function Detail({ picked, days, onClose }: { picked: Picked; days: number; onClose: () => void }) {
  const source = picked.type === "group" ? picked.group : picked.report;
  // The same group, day by day: every dimension the group is keyed on.
  const filters: ErrorFilters = {
    days,
    stage: source.stage ?? "",
    kind: source.kind ?? "",
    family: source.family ?? "",
    app_version: source.app_version ?? "",
    android_api_bucket: source.android_api_bucket ?? "",
    fatal: source.fatal ? "true" : "false",
  };
  const trend = useLoad(() => ops.errorSummary(filters), [JSON.stringify(filters)]);
  const rows: [string, React.ReactNode][] = [
    ["Stage", orUnknown(source.stage)],
    ["Kind", orUnknown(source.kind)],
    ["Severity", <Severity key="s" fatal={source.fatal} />],
    ["Model family", orUnknown(source.family)],
    ["App version", orUnknown(source.app_version)],
    ["Android API", orUnknown(source.android_api_bucket)],
    ["HTTP status", source.http_status_bucket ?? "none"],
  ];
  if (picked.type === "group") {
    rows.push(["Reports", count(picked.group.n)], ["First seen", dayLabel(picked.group.first_day)], ["Last seen", dayLabel(picked.group.last_day)]);
  } else {
    rows.unshift(["Report", String(picked.report.id)], ["Day", dayLabel(picked.report.created_day)]);
  }
  const crumbs = picked.type === "report" ? picked.report.breadcrumbs : null;
  return (
    <Drawer title={picked.type === "group" ? "Error group" : `Error report ${picked.report.id}`} onClose={onClose}>
      <h3 className="drawer-title">{stageKind(source.stage, source.kind)}</h3>
      <KeyValues rows={rows} />
      {crumbs ? (
        <>
          <h3 className="sub-title">Breadcrumb trail</h3>
          {crumbs.length ? (
            <ol className="steps">
              {crumbs.map((crumb, index) => (
                <li key={index} className={index === crumbs.length - 1 ? "step step-last" : "step"}>
                  <span className="step-dot">{index + 1}</span>
                  <span className="step-text">{crumb}</span>
                </li>
              ))}
            </ol>
          ) : (
            <p className="plain">This report carries no breadcrumbs.</p>
          )}
        </>
      ) : null}
      <h3 className="sub-title">Same group, last {days} {days === 1 ? "day" : "days"}</h3>
      {trend.data ? (
        <>
          <p className="plain">
            <b>{count(trend.data.total)}</b> reports in this group.
          </p>
          <LineArea
            labels={trend.data.by_day.map((d) => dayLabel(d.day))}
            series={[{ key: "total", label: "Reports", tone: source.fatal ? "bad" : "s1", area: true, values: trend.data.by_day.map((d) => d.total) }]}
            height={180}
            ariaLabel="Reports in this group per day"
          />
        </>
      ) : trend.error ? (
        <ErrorNote text={trend.error} />
      ) : (
        <Loading />
      )}
    </Drawer>
  );
}
