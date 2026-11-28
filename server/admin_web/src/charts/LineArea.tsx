import { useState, type MouseEvent } from "react";
import { compact, count } from "../lib/format";
import { ChartEmpty, ChartTip, Legend, niceTicks, useWidth, type Series } from "./base";

interface Props {
  labels: string[];
  series: (Series & { values: number[]; area?: boolean })[];
  height?: number;
  ariaLabel: string;
}

const PAD = { top: 12, right: 26, bottom: 26, left: 44 };

/** Change over an ordered axis: 2px lines, an optional soft area, a crosshair. */
export function LineArea({ labels, series, height = 200, ariaLabel }: Props) {
  const [ref, width] = useWidth<HTMLDivElement>();
  const [hover, setHover] = useState<number | null>(null);
  const max = Math.max(0, ...series.flatMap((s) => s.values));
  const ticks = niceTicks(max);
  const top = ticks[ticks.length - 1] ?? 1;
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
        {n === 0 || max === 0 ? (
          <ChartEmpty />
        ) : width > 0 ? (
          <svg width={width} height={height} role="img" aria-label={ariaLabel} onMouseMove={onMove} onMouseLeave={() => setHover(null)}>
            {ticks.map((tick) => (
              <g key={tick}>
                <line className="grid-line" x1={PAD.left} x2={width - PAD.right} y1={y(tick)} y2={y(tick)} />
                <text className="axis-text" x={PAD.left - 8} y={y(tick)} dy="0.32em" textAnchor="end">
                  {compact(tick)}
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
        {hover !== null && max > 0 ? (
          <ChartTip
            x={x(hover)}
            y={PAD.top}
            width={width}
            title={labels[hover] ?? ""}
            rows={series.map((s) => ({ label: s.label, value: count(s.values[hover] ?? 0), tone: s.tone }))}
          />
        ) : null}
      </div>
    </div>
  );
}
