import { useState, type ReactNode } from "react";
import { ChevronDown, ChevronUp } from "lucide-react";
import type { Detail } from "../api/types";
import { detailText, words } from "../lib/format";
import { IconButton } from "./controls";
import { KeyValues } from "./layout";

/**
 * A card whose details show in a popover on hover or keyboard focus, and stay
 * open in place after a click on the chevron.
 */
export function DetailCard({ className, details, children }: { className?: string; details: Record<string, Detail>; children: ReactNode }) {
  const [open, setOpen] = useState(false);
  const rows = Object.entries(details).map(([key, value]): [string, ReactNode] => [words(key), detailText(value)]);
  return (
    <article className={`card detail-card ${open ? "open" : ""} ${className ?? ""}`}>
      {children}
      {rows.length ? (
        <>
          <IconButton
            icon={open ? ChevronUp : ChevronDown}
            label={open ? "Hide details" : "Keep details open"}
            side="left"
            className="detail-toggle icon-btn-small"
            aria-expanded={open}
            onClick={() => setOpen(!open)}
          />
          <div className={open ? "detail-body" : "detail-body detail-pop"}>
            <KeyValues rows={rows} />
          </div>
        </>
      ) : null}
    </article>
  );
}
