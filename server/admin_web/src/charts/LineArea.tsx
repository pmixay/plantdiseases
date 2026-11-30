import { useState, type MouseEvent } from "react";
import { compact, count, percent } from "../lib/format";
import { ChartEmpty, ChartTip, Legend, niceTicks, useWidth, type Series } from "./base";

interface Props {
  labels: string[];
  series: (Series & { values: number[]; area?: boolean })[];
  height?: number;
  ariaLabel: string;
  /** Axis and tooltip text for a value; counts by default. */
  format?: (value: number) => string;
  /** A fixed top of the scale (1 for a 0..1 share); otherwise from the data. */
  top?: number;
}

// The right pad leaves room for half of the last axis label ("Nov 2026").
const PAD = { top: 12, right: 34, bottom: 26, left: 44 };

/** Change over an ordered axis: 2px lines, an optional soft area, a crosshair. */
export function LineArea({ labels, series, height = 200, ariaLabel, format, top: fixedTop }: Props) {
  const [ref, width] = useWidth<HTMLDivElement>();
  const [hover, setHover] = useState<number | null>(null);
  const max = Math.max(0, ...series.flatMap((s) => s.values));
  const ticks = fixedTop ? [0, 0.25, 0.5, 0.75, 1].map((step) => step * fixedTop) : niceTicks(max);
  const top = ticks[ticks.length - 1] ?? 1;
  const axisText = format ?? compact;
  const valueText = format ?? count;
  const innerW = Math.max(0, width - PAD.left - PAD.right);
  const innerH = height - PAD.top - PAD.bottom;
  const n = labels.length;
  const x = (index: number) => PAD.left + (n > 1 ? (innerW * index) / (n - 1) : innerW / 2);
  const y = (value: number) => PAD.top + innerH - (value / top) * innerH;
  const labelEvery = Math.max(1, Math.ceil(n / Math.max(1, Math.floor(innerW / 56))));

  const onMove = (event: MouseEvent<SVGSVGElement>) => {
    const box = event.currentTarget.getBoundingClientRect();
    const ratio = innerW > 0 ? (event.clientX - box.left - PAD.left) / innerW : 0;
    setHover(Math.max(0, Math.min(n - 1, Math.round(ratio * (n - 1)))));
  };

  return (
    <div className="chart">
      {series.length > 1 ? <Legend series={series} /> : null}
      <div className="chart-plot" ref={ref}>
        {n === 0 || (max === 0 && !fixedTop) ? (
          <ChartEmpty />
        ) : width > 0 ? (
          <svg width={width} height={height} role="img" aria-label={ariaLabel} onMouseMove={onMove} onMouseLeave={() => setHover(null)}>
            {ticks.map((tick) => (
              <g key={tick}>
                <line className="grid-line" x1={PAD.left} x2={width - PAD.right} y1={y(tick)} y2={y(tick)} />
                <text className="axis-text" x={PAD.left - 8} y={y(tick)} dy="0.32em" textAnchor="end">
                  {axisText(tick)}
                </text>
              </g>
            ))}
            {labels.map((label, index) =>
              index % labelEvery === 0 ? (
                <text key={label} className="axis-text" x={x(index)} y={height - 8} textAnchor="middle">
                  {label}
                </text>
              ) : null,
            )}
            {series.map((s) => {
              const points = s.values.map((value, index) => `${x(index)},${y(value)}`);
              const line = "M" + points.join("L");
              return (
                <g key={s.key}>
                  {s.area ? (
                    <path className={`fill-${s.tone} area`} d={`${line}L${x(n - 1)},${y(0)}L${x(0)},${y(0)}Z`} />
                  ) : null}
                  <path className={`stroke-${s.tone} line`} d={line} />
                  {n === 1 ? <circle className={`fill-${s.tone}`} cx={x(0)} cy={y(s.values[0] ?? 0)} r={4} /> : null}
                </g>
              );
            })}
            {hover !== null ? (
              <g>
                <line className="crosshair" x1={x(hover)} x2={x(hover)} y1={PAD.top} y2={y(0)} />
                {series.map((s) => (
                  <circle key={s.key} className={`fill-${s.tone} marker`} cx={x(hover)} cy={y(s.values[hover] ?? 0)} r={4.5} />
                ))}
              </g>
            ) : null}
            <line className="axis-line" x1={PAD.left} x2={width - PAD.right} y1={y(0)} y2={y(0)} />
          </svg>
        ) : null}
        {hover !== null && (max > 0 || fixedTop) ? (
          <ChartTip
            x={x(hover)}
            y={PAD.top}
            width={width}
            title={labels[hover] ?? ""}
            rows={series.map((s) => ({ label: s.label, value: valueText(s.values[hover] ?? 0), tone: s.tone }))}
          />
        ) : null}
      </div>
    </div>
  );
}

interface ShareProps {
  labels: string[];
  /** Raw counts per series; each point is drawn as its share of that point's total. */
  series: (Series & { values: number[] })[];
  height?: number;
  ariaLabel: string;
}

/** Shares of a whole over an ordered axis: stacked areas that always fill 0 to 100%. */
export function ShareArea({ labels, series, height = 220, ariaLabel }: ShareProps) {
  const [ref, width] = useWidth<HTMLDivElement>();
  const [hover, setHover] = useState<number | null>(null);
  const n = labels.length;
  const totals = labels.map((_, index) => series.reduce((sum, s) => sum + (s.values[index] ?? 0), 0));
  const innerW = Math.max(0, width - PAD.left - PAD.right);
  const innerH = height - PAD.top - PAD.bottom;
  const x = (index: number) => PAD.left + (n > 1 ? (innerW * index) / (n - 1) : innerW / 2);
  const y = (share: number) => PAD.top + innerH - share * innerH;
  const labelEvery = Math.max(1, Math.ceil(n / Math.max(1, Math.floor(innerW / 56))));
  const share = (s: { values: number[] }, index: number) => ((totals[index] ?? 0) > 0 ? (s.values[index] ?? 0) / (totals[index] ?? 1) : 0);
  // Cumulative bounds, bottom series first.
  const lower: number[][] = [];
  const upper: number[][] = [];
  labels.forEach((_, index) => {
    let base = 0;
    series.forEach((s, k) => {
      (lower[k] ??= [])[index] = base;
      base += share(s, index);
      (upper[k] ??= [])[index] = base;
    });
  });
  const onMove = (event: MouseEvent<SVGSVGElement>) => {
    const box = event.currentTarget.getBoundingClientRect();
    const ratio = innerW > 0 ? (event.clientX - box.left - PAD.left) / innerW : 0;
    setHover(Math.max(0, Math.min(n - 1, Math.round(ratio * (n - 1)))));
  };
  const empty = n === 0 || totals.every((total) => total === 0);
  return (
    <div className="chart">
      <Legend series={series} />
      <div className="chart-plot" ref={ref}>
        {empty ? (
          <ChartEmpty />
        ) : width > 0 ? (
          <svg width={width} height={height} role="img" aria-label={ariaLabel} onMouseMove={onMove} onMouseLeave={() => setHover(null)}>
            {series.map((s, k) => {
              const top = (upper[k] ?? []).map((value, index) => `${x(index)},${y(value)}`);
              const bottom = (lower[k] ?? []).map((value, index) => `${x(index)},${y(value)}`).reverse();
              return <path key={s.key} className={`fill-${s.tone} share-area`} d={`M${top.join("L")}L${bottom.join("L")}Z`} />;
            })}
            {[0, 0.25, 0.5, 0.75, 1].map((tick) => (
              <g key={tick}>
                <line className="grid-line share-grid" x1={PAD.left} x2={width - PAD.right} y1={y(tick)} y2={y(tick)} />
                <text className="axis-text" x={PAD.left - 8} y={y(tick)} dy="0.32em" textAnchor="end">
                  {Math.round(tick * 100)}%
                </text>
              </g>
            ))}
            {labels.map((label, index) =>
              index % labelEvery === 0 ? (
                <text key={label} className="axis-text" x={x(index)} y={height - 8} textAnchor="middle">
                  {label}
                </text>
              ) : null,
            )}
            {hover !== null ? <line className="crosshair crosshair-strong" x1={x(hover)} x2={x(hover)} y1={PAD.top} y2={y(0)} /> : null}
          </svg>
        ) : null}
        {hover !== null && !empty ? (
          <ChartTip
            x={x(hover)}
            y={PAD.top}
            width={width}
            title={labels[hover] ?? ""}
            rows={[...series]
              .reverse()
              .map((s) => ({ label: s.label, value: `${percent(s.values[hover] ?? 0, totals[hover] ?? 0)}, ${count(s.values[hover] ?? 0)}`, tone: s.tone }))}
          />
        ) : null}
      </div>
    </div>
  );
}
