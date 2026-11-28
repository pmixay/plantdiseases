// Status-page building blocks: a collapsible block per group and one slim
// row per item. A row's extra details show in a popover on hover or keyboard
// focus. Which blocks are open is kept for this tab.
import { useState, type ReactNode } from "react";
import { ChevronDown, type LucideIcon } from "lucide-react";
import { tabStorage } from "../api/http";
import { Chip } from "./layout";

export type Tone = "green" | "warn" | "bad" | "off";

const KEY = "pd_admin_open_";

function savedOpen(id: string, fallback: boolean): boolean {
  const value = tabStorage.get(KEY + id);
  return value === "1" ? true : value === "0" ? false : fallback;
}

interface GroupProps {
  /** Stable id for the remembered open state, e.g. "status.models". */
  id: string;
  title: string;
  icon?: LucideIcon;
  /** A compact state summary: "5 operational" or "1 degraded, 4 operational". */
  summary: string;
  tone: Tone;
  pill: string;
  /** Open on first view: groups with a problem start open. */
  defaultOpen: boolean;
  children: ReactNode;
}

export function GroupBlock({ id, title, icon: Icon, summary, tone, pill, defaultOpen, children }: GroupProps) {
  const [open, setOpen] = useState(() => savedOpen(id, defaultOpen));
  const toggle = () => {
    tabStorage.set(KEY + id, open ? "0" : "1");
    setOpen(!open);
  };
  const bodyId = "group-" + id.replace(/[^a-z0-9]+/gi, "-");
  return (
    <section className={`group group-${tone} ${open ? "open" : ""}`}>
      <button type="button" className="group-head" aria-expanded={open} aria-controls={bodyId} onClick={toggle}>
        <span className={`group-dot dot-${tone}`} aria-hidden="true" />
        {Icon ? <Icon size={18} aria-hidden="true" className="group-icon" /> : null}
        <span className="group-title">{title}</span>
        <span className="group-summary">{summary}</span>
        <Chip tone={tone}>{pill}</Chip>
        <ChevronDown size={18} aria-hidden="true" className="group-chevron" />
      </button>
      {open ? (
        <ul className="group-body" id={bodyId}>
          {children}
        </ul>
      ) : null}
    </section>
  );
}

interface RowProps {
  icon: LucideIcon;
  tone: Tone;
  name: string;
  summary?: ReactNode;
  /** Extra columns before the pill: a meter, figures, a reset time. */
  middle?: ReactNode;
  pill: string;
  details: [string, ReactNode][];
}

export function SlimRow({ icon: Icon, tone, name, summary, middle, pill, details }: RowProps) {
  return (
    <li className={`slim-row ${details.length ? "has-details" : ""}`} tabIndex={details.length ? 0 : undefined}>
      <span className={`slim-icon icon-${tone}`}>
        <Icon size={17} aria-hidden="true" />
      </span>
      <span className="slim-main">
        <span className="slim-name">{name}</span>
        {summary ? <span className="slim-summary">{summary}</span> : null}
      </span>
      {middle ? <span className="slim-middle">{middle}</span> : null}
      <span className="slim-pill">
        <Chip tone={tone}>{pill}</Chip>
      </span>
      {details.length ? (
        <div className="slim-pop" role="tooltip">
          <strong className="slim-pop-title">{name}</strong>
          <dl className="kv">
            {details.map(([key, value]) => (
              <div key={key} className="kv-row">
                <dt>{key}</dt>
                <dd>{value}</dd>
              </div>
            ))}
          </dl>
        </div>
      ) : null}
    </li>
  );
}
