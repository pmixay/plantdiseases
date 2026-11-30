import { useState } from "react";
import { compact, count } from "../lib/format";
import { ChartEmpty, ChartTip, Legend, niceTicks, useWidth, type Series } from "./base";

export interface BarDatum {
  label: string;
  /** One value per series key. */
  values: Record<string, number>;
}

interface Props {
  data: BarDatum[];
  series: Series[];
  height?: number;
  ariaLabel: string;
  totalLabel?: string;
}

const PAD = { top: 12, right: 8, bottom: 26, left: 44 };

function topRounded(x: number, y: number, w: number, h: number, r: number): string {
  const radius = Math.min(r, w / 2, h);
  return `M${x},${y + h}V${y + radius}Q${x},${y} ${x + radius},${y}H${x + w - radius}Q${x + w},${y} ${x + w},${y + radius}V${y + h}Z`;
}

/** Vertical bars over an ordered axis; several series stack on one scale. */
export function StackedBars({ data, series, height = 240, ariaLabel, totalLabel = "Total" }: Props) {
  const [ref, width] = useWidth<HTMLDivElement>();
  const [hover, setHover] = useState<number | null>(null);
  const totals = data.map((d) => series.reduce((sum, s) => sum + (d.values[s.key] ?? 0), 0));
  const max = Math.max(0, ...totals);
  const ticks = niceTicks(max);
  const top = ticks[ticks.length - 1] ?? 1;
  const innerW = Math.max(0, width - PAD.left - PAD.right);
  const innerH = height - PAD.top - PAD.bottom;
  const band = data.length ? innerW / data.length : 0;
  const barW = Math.max(2, Math.min(36, band * 0.62));
  const y = (value: number) => PAD.top + innerH - (value / top) * innerH;
  const labelEvery = Math.max(1, Math.ceil(data.length / Math.max(1, Math.floor(innerW / 56))));
  const hovered = hover === null ? undefined : data[hover];

  return (
    <div className="chart">
      {series.length > 1 ? <Legend series={series} /> : null}
      <div className="chart-plot" ref={ref}>
        {max === 0 ? (
          <ChartEmpty />
        ) : width > 0 ? (
          <svg width={width} height={height} role="img" aria-label={ariaLabel} onMouseLeave={() => setHover(null)}>
            {ticks.map((tick) => (
              <g key={tick}>
                <line className="grid-line" x1={PAD.left} x2={width - PAD.right} y1={y(tick)} y2={y(tick)} />
                <text className="axis-text" x={PAD.left - 8} y={y(tick)} dy="0.32em" textAnchor="end">
                  {compact(tick)}
                </text>
              </g>
            ))}
            {data.map((datum, index) => {
              const x = PAD.left + band * index + (band - barW) / 2;
              let base = 0;
              const present = series.filter((s) => (datum.values[s.key] ?? 0) > 0);
              return (
                <g key={datum.label} className={hover === null || hover === index ? "bar" : "bar bar-dim"}>
                  {present.map((s, order) => {
                    const value = datum.values[s.key] ?? 0;
                    const y1 = y(base + value);
                    const h = Math.max(1, y(base) - y1 - (order > 0 ? 2 : 0));
                    base += value;
                    const last = order === present.length - 1;
                    return last ? (
                      <path key={s.key} className={`fill-${s.tone}`} d={topRounded(x, y1, barW, h, 4)} />
                    ) : (
                      <rect key={s.key} className={`fill-${s.tone}`} x={x} y={y1} width={barW} height={h} />
                    );
                  })}
                  {index % labelEvery === 0 ? (
                    <text className="axis-text" x={x + barW / 2} y={height - 8} textAnchor="middle">
                      {datum.label}
                    </text>
                  ) : null}
                  <rect
                    className="hit"
                    x={PAD.left + band * index}
                    y={PAD.top}
                    width={band}
                    height={innerH}
                    onMouseEnter={() => setHover(index)}
                  />
                </g>
              );
            })}
            <line className="axis-line" x1={PAD.left} x2={width - PAD.right} y1={y(0)} y2={y(0)} />
          </svg>
        ) : null}
        {hovered && hover !== null ? (
          <ChartTip
            x={PAD.left + band * hover + band / 2}
            y={PAD.top}
            width={width}
            title={hovered.label}
            rows={[
              ...series.map((s) => ({ label: s.label, value: count(hovered.values[s.key] ?? 0), tone: s.tone })),
              ...(series.length > 1 ? [{ label: totalLabel, value: count(totals[hover] ?? 0) }] : []),
            ]}
          />
        ) : null}
      </div>
    </div>
  );
}

/** One series of vertical bars: the single-series case of StackedBars. */
export function BarChart({ data, label, tone = "s1", height, ariaLabel }: { data: { label: string; value: number }[]; label: string; tone?: Series["tone"]; height?: number; ariaLabel: string }) {
  return (
    <StackedBars
      data={data.map((d) => ({ label: d.label, values: { value: d.value } }))}
      series={[{ key: "value", label, tone }]}
      height={height}
      ariaLabel={ariaLabel}
    />
  );
}
