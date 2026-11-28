import { count, percent } from "../lib/format";
import { ChartEmpty, type SeriesTone } from "./base";

export interface BarRow {
  label: string;
  value: number;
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
  const sorted = ordered ? rows : [...rows].filter((row) => row.value > 0).sort((a, b) => b.value - a.value);
  if (!sorted.length) return <ChartEmpty />;
  const shown = sorted.slice(0, limit);
  const rest = sorted.slice(limit).reduce((sum, row) => sum + row.value, 0);
  const max = Math.max(1, ...shown.map((row) => row.value));
  const total = sorted.reduce((sum, row) => sum + row.value, 0);
  return (
    <ul className="bar-list" aria-label={ariaLabel}>
      {shown.map((row) => {
        const body = (
          <>
            <span className="bar-list-label" title={row.label}>
              {row.label}
            </span>
            <span className="bar-list-track">
              <span className={`bar-list-fill swatch-${tone}`} style={{ width: `${row.value > 0 ? Math.max(1.5, (row.value / max) * 100) : 0}%` }} />
            </span>
            <span className="bar-list-value">
              <b>{count(row.value)}</b> {percent(row.value, total)}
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
      {rest > 0 ? (
        <li>
          <div className="bar-list-row">
            <span className="bar-list-label">{sorted.length - limit} more</span>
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
