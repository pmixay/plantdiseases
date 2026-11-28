import { count, percent } from "../lib/format";
import { HiddenCount } from "../ui/controls";
import { ChartEmpty, type SeriesTone } from "./base";

export interface BarRow {
  label: string;
  value: number;
  /** A small cell the server withheld: shown as "< 5", never as a bar. */
  hidden?: boolean;
}

interface Props {
  rows: BarRow[];
  tone?: SeriesTone;
  limit?: number;
  ariaLabel: string;
  /** Keep the given order instead of ranking by value (for ordered steps). */
  ordered?: boolean;
  onPick?: (row: BarRow) => void;
}

/** Ranked horizontal bars with the value at the end of each row. */
export function BarList({ rows, tone = "s1", limit = 8, ariaLabel, ordered, onPick }: Props) {
  const sorted = ordered
    ? rows
    : [...rows.filter((row) => !row.hidden && row.value > 0).sort((a, b) => b.value - a.value), ...rows.filter((row) => row.hidden)];
  if (!sorted.length) return <ChartEmpty />;
  const shown = sorted.slice(0, limit);
  const rest = sorted.slice(limit).reduce((sum, row) => sum + (row.hidden ? 0 : row.value), 0);
  const restCount = sorted.length - shown.length;
  const max = Math.max(1, ...shown.map((row) => (row.hidden ? 0 : row.value)));
  const total = sorted.reduce((sum, row) => sum + (row.hidden ? 0 : row.value), 0);
  return (
    <ul className="bar-list" aria-label={ariaLabel}>
      {shown.map((row) => {
        const body = (
          <>
            <span className="bar-list-label" title={row.label}>
              {row.label}
            </span>
            <span className="bar-list-track">
              {row.hidden ? null : (
                <span className={`bar-list-fill swatch-${tone}`} style={{ width: `${row.value > 0 ? Math.max(1.5, (row.value / max) * 100) : 0}%` }} />
              )}
            </span>
            <span className="bar-list-value">
              {row.hidden ? (
                <HiddenCount side="left" />
              ) : (
                <>
                  <b>{count(row.value)}</b> {percent(row.value, total)}
                </>
              )}
            </span>
          </>
        );
        return (
          <li key={row.label}>
            {onPick ? (
              <button type="button" className="bar-list-row bar-list-pick" onClick={() => onPick(row)}>
                {body}
              </button>
            ) : (
              <div className="bar-list-row">{body}</div>
            )}
          </li>
        );
      })}
      {restCount > 0 && (rest > 0 || sorted.slice(limit).some((row) => row.hidden)) ? (
        <li>
          <div className="bar-list-row">
            <span className="bar-list-label">{restCount} more</span>
            <span className="bar-list-track" />
            <span className="bar-list-value">
              <b>{count(rest)}</b> {percent(rest, total)}
            </span>
          </div>
        </li>
      ) : null}
    </ul>
  );
}
