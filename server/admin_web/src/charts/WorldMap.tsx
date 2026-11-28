import { useMemo, useState, type MouseEvent } from "react";
import { count } from "../lib/format";
import { HIDDEN_TIP } from "../ui/controls";
import { ChartTip } from "./base";
import { WORLD, WORLD_HEIGHT, WORLD_WIDTH } from "./world";

export interface MapValue {
  value: number | null;
  hidden?: boolean;
}

interface Props {
  /** Keyed by ISO 3166-1 alpha-2 code, upper case. */
  values: Record<string, MapValue>;
  metricLabel: string;
  nameOf: (code: string) => string;
  selected?: string | null;
  onPick?: (code: string) => void;
  ariaLabel: string;
}

const STEPS = 5;

/** A round 1, 2 or 5 times a power of ten near the value. */
function nice(value: number): number {
  const power = 10 ** Math.floor(Math.log10(value));
  const step = [1, 2, 5, 10].find((m) => m * power >= value * 0.75) ?? 10;
  return step * power;
}

/** Up to five upper bounds on a log scale with round numbers, the last one the
 *  maximum: a country ten times bigger sits a class or so higher, and one huge
 *  country does not wash every other one out. */
function breaks(values: number[]): number[] {
  const shown = values.filter((value) => value > 0);
  if (!shown.length) return [];
  const max = Math.max(...shown);
  const min = Math.max(1, Math.min(...shown));
  if (max <= 5) return [max];
  const ratio = Math.log10(max) - Math.log10(min);
  const cuts: number[] = [];
  for (let step = 1; step < STEPS; step += 1) {
    const cut = nice(10 ** (Math.log10(min) + (ratio * step) / STEPS));
    if (cut < max && cut > (cuts[cuts.length - 1] ?? 0)) cuts.push(cut);
  }
  cuts.push(max);
  return cuts;
}

/** A choropleth of countries, one green ramp, with a hover card and an
 *  optional pick for drill-down. Countries too small for the 1:110m outlines
 *  are not drawn; the ranking beside the map lists them. */
export function WorldMap({ values, metricLabel, nameOf, selected, onPick, ariaLabel }: Props) {
  const [hover, setHover] = useState<{ code: string; x: number; y: number; width: number } | null>(null);
  const cuts = useMemo(() => breaks(Object.values(values).map((item) => item.value ?? 0)), [values]);
  const step = (item: MapValue | undefined): string => {
    if (!item) return "map-empty";
    if (item.hidden || item.value === null) return "map-q1";
    if (item.value <= 0) return "map-empty";
    const index = cuts.findIndex((cut) => item.value !== null && item.value <= cut);
    const at = index < 0 ? cuts.length - 1 : index;
    // Spread fewer classes over the ramp's darker end.
    return `map-q${STEPS - cuts.length + at + 1}`;
  };
  const onMove = (code: string) => (event: MouseEvent<SVGPathElement>) => {
    const box = event.currentTarget.ownerSVGElement?.parentElement?.getBoundingClientRect();
    if (!box) return;
    setHover({ code, x: event.clientX - box.left, y: event.clientY - box.top + 14, width: box.width });
  };
  const hovered = hover ? values[hover.code] : undefined;
  const legend = cuts.map((cut, index) => {
    const from = index === 0 ? 1 : (cuts[index - 1] ?? 0) + 1;
    return { tone: `map-q${STEPS - cuts.length + index + 1}`, text: from >= cut ? count(cut) : `${count(from)} to ${count(cut)}` };
  });
  return (
    <div className="world">
      <div className="chart-plot world-plot">
        <svg viewBox={`0 0 ${WORLD_WIDTH} ${WORLD_HEIGHT}`} className="world-svg" role="img" aria-label={ariaLabel} onMouseLeave={() => setHover(null)}>
          {Object.entries(WORLD).map(([code, d]) => (
            <path
              key={code}
              d={d}
              data-code={code}
              className={`map-country ${step(values[code])} ${code === selected ? "map-selected" : ""} ${values[code] && onPick ? "map-pick" : ""}`}
              onMouseMove={onMove(code)}
              onClick={values[code] && onPick ? () => onPick(code) : undefined}
            />
          ))}
          {selected && WORLD[selected] ? <path d={WORLD[selected]} className="map-country map-outline" /> : null}
        </svg>
        {hover ? (
          <ChartTip
            x={hover.x}
            y={hover.y}
            width={hover.width}
            title={nameOf(hover.code)}
            rows={[
              {
                label: metricLabel,
                value: !hovered ? "None" : hovered.hidden || hovered.value === null ? "< 5" : count(hovered.value),
              },
              ...(hovered && (hovered.hidden || hovered.value === null) ? [{ label: HIDDEN_TIP, value: "" }] : []),
              ...(hovered && onPick ? [{ label: "Click for regions", value: "" }] : []),
            ]}
          />
        ) : null}
      </div>
      <ul className="legend world-legend" aria-label={`${metricLabel} scale`}>
        <li>
          <span className="swatch map-swatch map-empty" aria-hidden="true" />
          None
        </li>
        {legend.map((item) => (
          <li key={item.tone}>
            <span className={`swatch map-swatch ${item.tone}`} aria-hidden="true" />
            {item.text}
          </li>
        ))}
      </ul>
    </div>
  );
}
