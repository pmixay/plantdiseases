// Shared pieces of the dependency-free SVG chart layer. Colour comes from CSS
// classes (fill-*, stroke-*, swatch-*) bound to theme tokens, so a chart
// follows the light and dark themes without knowing either.
import { useEffect, useRef, useState, type ReactNode } from "react";

export type SeriesTone = "s1" | "s2" | "s3" | "s4" | "s5" | "s6" | "s7" | "s8" | "o1" | "o2" | "o3" | "o4" | "o5" | "bad" | "muted";

export interface Series {
  key: string;
  label: string;
  tone: SeriesTone;
}

/** Fixed order: colour follows the entity, never its rank. */
export const TONES: readonly SeriesTone[] = ["s1", "s2", "s3", "s4", "s5"];

/** The eight categorical slots, for charts that show up to eight named series
 *  plus "Other". The order was checked for colour-blind separation. */
export const TONES8: readonly SeriesTone[] = ["s1", "s2", "s3", "s4", "s5", "s6", "s7", "s8"];

/** One-hue ordinal steps, light to dark, for buckets that have an order. */
export const ORDINAL: readonly SeriesTone[] = ["o1", "o2", "o3", "o4", "o5"];

export function useWidth<T extends HTMLElement>(): [React.RefObject<T>, number] {
  const ref = useRef<T>(null);
  const [width, setWidth] = useState(0);
  useEffect(() => {
    const node = ref.current;
    if (!node) return undefined;
    setWidth(node.clientWidth);
    const observer = new ResizeObserver((entries) => {
      const entry = entries[0];
      if (entry) setWidth(Math.round(entry.contentRect.width));
    });
    observer.observe(node);
    return () => observer.disconnect();
  }, []);
  return [ref, width];
}

/** Round axis steps: 0, 5, 10, 15 rather than 0, 4.3, 8.6. */
export function niceTicks(max: number, target = 4): number[] {
  if (max <= 0) return [0, 1];
  const rough = max / target;
  const power = 10 ** Math.floor(Math.log10(rough));
  const step = Math.max(1, [1, 2, 5, 10].map((m) => m * power).find((s) => s >= rough) ?? rough);
  const ticks: number[] = [];
  for (let value = 0; value < max + step; value += step) ticks.push(value);
  return ticks;
}

export function Legend({ series }: { series: Series[] }) {
  return (
    <ul className="legend">
      {series.map((item) => (
        <li key={item.key}>
          <span className={`swatch swatch-${item.tone}`} aria-hidden="true" />
          {item.label}
        </li>
      ))}
    </ul>
  );
}

export interface TipRow {
  label: string;
  value: string;
  tone?: SeriesTone;
}

export function ChartTip({ x, y, width, title, rows }: { x: number; y: number; width: number; title: string; rows: TipRow[] }) {
  const flip = x > width / 2;
  return (
    <div className={flip ? "chart-tip chart-tip-left" : "chart-tip"} style={{ left: `${x}px`, top: `${y}px` }}>
      <strong>{title}</strong>
      {rows.map((row) => (
        <div key={row.label} className="chart-tip-row">
          {row.tone ? <span className={`swatch swatch-${row.tone}`} aria-hidden="true" /> : null}
          <span>{row.label}</span>
          <b>{row.value}</b>
        </div>
      ))}
    </div>
  );
}

export function ChartEmpty({ children = "No data in this range." }: { children?: ReactNode }) {
  return <p className="chart-empty">{children}</p>;
}
