import { ArrowUpRight, type LucideIcon } from "lucide-react";
import { Tip } from "../ui/controls";
import type { SeriesTone } from "./base";

/** A bare trend line for a tile: no axes, the last point marked. It gives way
 *  to the number beside it when the tile is narrow. */
export function Sparkline({ values, tone = "s1", width = 112, height = 34 }: { values: number[]; tone?: SeriesTone | "on-accent"; width?: number; height?: number }) {
  if (values.length < 2) return null;
  const max = Math.max(1, ...values);
  const x = (index: number) => 3 + ((width - 6) * index) / (values.length - 1);
  const y = (value: number) => height - 4 - (value / max) * (height - 8);
  const line = "M" + values.map((value, index) => `${x(index).toFixed(1)},${y(value).toFixed(1)}`).join("L");
  const last = values.length - 1;
  return (
    <svg className="spark" width={width} height={height} viewBox={`0 0 ${width} ${height}`} preserveAspectRatio="none" aria-hidden="true" focusable="false">
      <path className={`fill-${tone} area`} d={`${line}L${x(last)},${height}L${x(0)},${height}Z`} />
      <path className={`stroke-${tone} line`} d={line} />
      <circle className={`fill-${tone}`} cx={x(last)} cy={y(values[last] ?? 0)} r={3} />
    </svg>
  );
}

interface Props {
  label: string;
  value: string;
  hint?: string;
  icon?: LucideIcon;
  accent?: boolean;
  spark?: number[];
  sparkTone?: SeriesTone;
  /** Makes the whole tile a link to the page that explains the number. */
  onOpen?: () => void;
  openLabel?: string;
}

/** One headline number. `accent` paints the tile with the brand gradient. */
export function StatTile({ label, value, hint, icon: Icon, accent, spark, sparkTone = "s1", onOpen, openLabel }: Props) {
  const className = (accent ? "tile tile-accent" : "tile") + (onOpen ? " tile-link" : "");
  const body = (
    <>
      <div className="tile-label">
        {Icon ? <Icon size={15} aria-hidden="true" /> : null}
        <span className="tile-label-text">{label}</span>
        {onOpen ? <ArrowUpRight size={15} aria-hidden="true" className="tile-open" /> : null}
      </div>
      <div className="tile-row">
        <div className="tile-value" title={value}>
          {value}
        </div>
        {spark ? <Sparkline values={spark} tone={accent ? "on-accent" : sparkTone} /> : null}
      </div>
      {hint ? <div className="tile-hint">{hint}</div> : null}
    </>
  );
  if (onOpen) {
    const tip = openLabel ?? "Open details";
    return (
      <Tip label={tip} side="top">
        <button type="button" className={className} aria-label={`${label}: ${value}. ${tip}`} onClick={onOpen}>
          {body}
        </button>
      </Tip>
    );
  }
  return <div className={className}>{body}</div>;
}
