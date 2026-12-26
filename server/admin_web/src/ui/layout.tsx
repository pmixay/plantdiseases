import { useEffect, type ReactNode } from "react";
import { CircleAlert, LoaderCircle, RefreshCw, X, type LucideIcon } from "lucide-react";
import { IconButton } from "./controls";

export function PageHeader({ title, subtitle, children }: { title: string; subtitle?: string; children?: ReactNode }) {
  return (
    <header className="page-head">
      <div className="page-head-text">
        <h1>{title}</h1>
        {subtitle ? <p>{subtitle}</p> : null}
      </div>
      {children ? <div className="page-head-actions">{children}</div> : null}
    </header>
  );
}

export function Refresh({ loading, onClick }: { loading: boolean; onClick: () => void }) {
  return <IconButton icon={RefreshCw} label="Refresh" side="left" spin={loading} onClick={onClick} />;
}

export function Card({ title, icon: Icon, actions, className, children }: { title?: string; icon?: LucideIcon; actions?: ReactNode; className?: string; children: ReactNode }) {
  return (
    <section className={`card ${className ?? ""}`}>
      {title || actions ? (
        <div className="card-head">
          {title ? (
            <h2>
              {Icon ? <Icon size={16} aria-hidden="true" /> : null}
              {title}
            </h2>
          ) : (
            <span />
          )}
          {actions ? <div className="card-actions">{actions}</div> : null}
        </div>
      ) : null}
      {children}
    </section>
  );
}

export function EmptyState({ icon: Icon, title, text }: { icon: LucideIcon; title: string; text?: string }) {
  return (
    <div className="empty">
      <span className="empty-icon">
        <Icon size={32} aria-hidden="true" />
      </span>
      <h2>{title}</h2>
      {text ? <p>{text}</p> : null}
    </div>
  );
}

export function Loading() {
  return (
    <div className="loading" role="status">
      <LoaderCircle size={20} className="spin" aria-hidden="true" />
      <span>Loading...</span>
    </div>
  );
}

export function ErrorNote({ text }: { text: string }) {
  return (
    <p className="note note-error" role="alert">
      <CircleAlert size={16} aria-hidden="true" />
      <span>Refused: {text}</span>
    </p>
  );
}

/** Loading, refusal or the content, in that order of need. */
export function Load<T>({ state, children }: { state: { data: T | null; error: string | null; loading: boolean }; children: (data: T) => ReactNode }) {
  if (state.data === null) {
    if (state.error) return <ErrorNote text={state.error} />;
    return <Loading />;
  }
  return (
    <>
      {state.error ? <ErrorNote text={state.error} /> : null}
      {children(state.data)}
    </>
  );
}

export function Chip({ children, tone = "plain", icon: Icon }: { children: ReactNode; tone?: "plain" | "green" | "warn" | "bad" | "off"; icon?: LucideIcon }) {
  return (
    <span className={`chip chip-${tone}`}>
      {Icon ? <Icon size={13} aria-hidden="true" /> : null}
      {children}
    </span>
  );
}

export function Drawer({ title, onClose, children }: { title: string; onClose: () => void; children: ReactNode }) {
  useEffect(() => {
    const onKey = (event: KeyboardEvent) => {
      if (event.key === "Escape") onClose();
    };
    document.addEventListener("keydown", onKey);
    return () => document.removeEventListener("keydown", onKey);
  }, [onClose]);
  return (
    <div className="drawer-layer">
      <button type="button" className="drawer-scrim" aria-label="Close details" onClick={onClose} />
      <aside className="drawer" role="dialog" aria-modal="true" aria-label={title}>
        <div className="drawer-head">
          <h2>{title}</h2>
          <IconButton icon={X} label="Close" side="left" onClick={onClose} />
        </div>
        <div className="drawer-body">{children}</div>
      </aside>
    </div>
  );
}

export function KeyValues({ rows }: { rows: [string, ReactNode][] }) {
  return (
    <dl className="kv">
      {rows.map(([key, value]) => (
        <div key={key} className="kv-row">
          <dt>{key}</dt>
          <dd>{value}</dd>
        </div>
      ))}
    </dl>
  );
}

/** A share of a whole as a bar. The fill width is set through the CSSOM. */
export function Meter({ value, max, tone = "green", label }: { value: number; max: number; tone?: "green" | "warn" | "bad" | "off"; label: string }) {
  const share = max > 0 ? Math.min(1, Math.max(0, value / max)) : 0;
  return (
    <div className="meter" role="meter" aria-label={label} aria-valuemin={0} aria-valuemax={max} aria-valuenow={value}>
      <div className={`meter-fill meter-${tone}`} style={{ width: `${share * 100}%` }} />
    </div>
  );
}
