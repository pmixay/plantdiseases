import { useState } from "react";
import { compact, count, percent } from "../lib/format";
import { ChartEmpty, TONES, type SeriesTone } from "./base";

export interface Slice {
  label: string;
  value: number;
  tone?: SeriesTone;
}

const SIZE = 148;
const R = 58;
const STROKE = 20;
const MAX_SLICES = 5;

/** Fold everything past the palette into "Other": no generated hues. */
function folded(slices: Slice[]): Slice[] {
  const sorted = slices.filter((s) => s.value > 0);
  if (sorted.length <= MAX_SLICES) return sorted;
  const head = sorted.slice(0, MAX_SLICES - 1);
  const rest = sorted.slice(MAX_SLICES - 1).reduce((sum, s) => sum + s.value, 0);
  return [...head, { label: "Other", value: rest, tone: "muted" }];
}

/** Parts of a whole for a handful of categories; the legend carries the values. */
export function Donut({ slices, ariaLabel, centerLabel }: { slices: Slice[]; ariaLabel: string; centerLabel: string }) {
  const [hover, setHover] = useState<number | null>(null);
  const parts = folded(slices);
  const total = parts.reduce((sum, s) => sum + s.value, 0);
  if (!total) return <ChartEmpty />;
  const circumference = 2 * Math.PI * R;
  const gap = parts.length > 1 ? 2 : 0;
  let offset = 0;
  const shown = hover === null ? null : parts[hover];
  return (
    <div className="donut">
      <svg width={SIZE} height={SIZE} viewBox={`0 0 ${SIZE} ${SIZE}`} role="img" aria-label={ariaLabel}>
        <g transform={`rotate(-90 ${SIZE / 2} ${SIZE / 2})`}>
          {parts.map((slice, index) => {
            const length = (slice.value / total) * circumference;
            const dash = Math.max(0.5, length - gap);
            const node = (
              <circle
                key={slice.label}
                className={`stroke-${slice.tone ?? TONES[index] ?? "muted"} donut-arc ${hover !== null && hover !== index ? "bar-dim" : ""}`}
                cx={SIZE / 2}
                cy={SIZE / 2}
                r={R}
                strokeWidth={STROKE}
                strokeDasharray={`${dash} ${circumference - dash}`}
                strokeDashoffset={-offset}
                onMouseEnter={() => setHover(index)}
                onMouseLeave={() => setHover(null)}
              />
            );
            offset += length;
            return node;
          })}
        </g>
        <text className="donut-total" x={SIZE / 2} y={SIZE / 2 - 2} textAnchor="middle">
          {compact(shown ? shown.value : total)}
        </text>
        <text className="axis-text" x={SIZE / 2} y={SIZE / 2 + 16} textAnchor="middle">
          {shown ? percent(shown.value, total) : centerLabel}
        </text>
      </svg>
      <ul className="legend legend-column">
        {parts.map((slice, index) => (
          <li key={slice.label} onMouseEnter={() => setHover(index)} onMouseLeave={() => setHover(null)}>
            <span className={`swatch swatch-${slice.tone ?? TONES[index] ?? "muted"}`} aria-hidden="true" />
            <span className="legend-name">{slice.label}</span>
            <b>{count(slice.value)}</b>
            <span>{percent(slice.value, total)}</span>
          </li>
        ))}
      </ul>
    </div>
  );
}
