import { useState, type MouseEvent } from "react";
import { count, percent } from "../lib/format";
import { ChartEmpty, ChartTip, Legend, type Series } from "./base";

export interface ShareRow {
  label: string;
  values: Record<string, number>;
}

/** One 100% bar per row, split by series in a fixed order (for example
 *  confidence buckets per class). The total sits at the end of each row. */
export function ShareBars({ rows, series, ariaLabel, totalLabel = "Total" }: { rows: ShareRow[]; series: Series[]; ariaLabel: string; totalLabel?: string }) {
  const [hover, setHover] = useState<{ row: number; x: number; y: number; width: number } | null>(null);
  const totals = rows.map((row) => series.reduce((sum, s) => sum + (row.values[s.key] ?? 0), 0));
  if (!rows.length || totals.every((total) => total === 0)) return <ChartEmpty />;
  const onMove = (index: number) => (event: MouseEvent<HTMLLIElement>) => {
    const list = event.currentTarget.parentElement?.getBoundingClientRect();
    const box = event.currentTarget.getBoundingClientRect();
    if (!list) return;
    setHover({ row: index, x: event.clientX - list.left, y: box.bottom - list.top + 4, width: list.width });
  };
  const hovered = hover ? rows[hover.row] : undefined;
  const hoveredTotal = hover ? (totals[hover.row] ?? 0) : 0;
  return (
    <div className="chart">
      <Legend series={series} />
      <div className="chart-plot">
        <ul className="share-bars" aria-label={ariaLabel} onMouseLeave={() => setHover(null)}>
          {rows.map((row, index) => {
            const total = totals[index] ?? 0;
            return (
              <li key={row.label} className={hover && hover.row !== index ? "share-row bar-dim" : "share-row"} onMouseMove={onMove(index)}>
                <span className="share-label" title={row.label}>
                  {row.label}
                </span>
                <span className="share-track">
                  {series.map((s) => {
                    const value = row.values[s.key] ?? 0;
                    return value > 0 && total > 0 ? <span key={s.key} className={`share-seg swatch-${s.tone}`} style={{ width: `${(value / total) * 100}%` }} /> : null;
                  })}
                </span>
                <span className="share-total">{count(total)}</span>
              </li>
            );
          })}
        </ul>
        {hover && hovered ? (
          <ChartTip
            x={hover.x}
            y={hover.y}
            width={hover.width}
            title={hovered.label}
            rows={[
              ...series.map((s) => ({ label: s.label, value: `${count(hovered.values[s.key] ?? 0)}, ${percent(hovered.values[s.key] ?? 0, hoveredTotal)}`, tone: s.tone })),
              { label: totalLabel, value: count(hoveredTotal) },
            ]}
          />
        ) : null}
      </div>
    </div>
  );
}
