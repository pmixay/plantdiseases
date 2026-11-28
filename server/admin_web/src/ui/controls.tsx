import type { ButtonHTMLAttributes, ReactNode } from "react";
import type { LucideIcon } from "lucide-react";

type Side = "top" | "bottom" | "left" | "right";

/** A hover and keyboard-focus tooltip. The label is plain text, drawn by CSS. */
export function Tip({ label, side = "top", wrap, children }: { label: string; side?: Side; wrap?: boolean; children: ReactNode }) {
  return (
    <span className={`tip tip-${side}${wrap ? " tip-wrap" : ""}`} data-tip={label}>
      {children}
    </span>
  );
}

type Tone = "plain" | "primary" | "danger";

interface IconButtonProps extends Omit<ButtonHTMLAttributes<HTMLButtonElement>, "children" | "aria-label"> {
  icon: LucideIcon;
  label: string;
  tone?: Tone;
  side?: Side;
  spin?: boolean;
}

/** An icon-only action: the label is its accessible name and its tooltip. */
export function IconButton({ icon: Icon, label, tone = "plain", side = "top", spin, className, ...rest }: IconButtonProps) {
  return (
    <Tip label={label} side={side}>
      <button type="button" aria-label={label} className={`icon-btn tone-${tone} ${className ?? ""}`} {...rest}>
        <Icon size={18} aria-hidden="true" className={spin ? "spin" : undefined} />
      </button>
    </Tip>
  );
}

interface ButtonProps extends ButtonHTMLAttributes<HTMLButtonElement> {
  icon?: LucideIcon;
  tone?: Tone;
}

export function Button({ icon: Icon, tone = "plain", className, children, ...rest }: ButtonProps) {
  return (
    <button type="button" className={`btn tone-${tone} ${className ?? ""}`} {...rest}>
      {Icon ? <Icon size={16} aria-hidden="true" /> : null}
      <span>{children}</span>
    </button>
  );
}

export function Field({ label, children, grow }: { label: string; children: ReactNode; grow?: boolean }) {
  return (
    <label className={grow ? "field field-grow" : "field"}>
      <span className="field-label">{label}</span>
      {children}
    </label>
  );
}

interface SelectProps<T extends string> {
  value: T;
  options: readonly T[];
  onChange: (value: T) => void;
  labelOf?: (value: T) => string;
  disabled?: boolean;
  ariaLabel?: string;
}

export function Select<T extends string>({ value, options, onChange, labelOf, disabled, ariaLabel }: SelectProps<T>) {
  return (
    <select
      className="input"
      value={value}
      disabled={disabled}
      aria-label={ariaLabel}
      onChange={(event) => onChange(event.target.value as T)}
    >
      {options.map((option) => (
        <option key={option} value={option}>
          {labelOf ? labelOf(option) : option}
        </option>
      ))}
    </select>
  );
}

export interface TabItem<T extends string> {
  key: T;
  label: string;
  icon?: LucideIcon;
  badge?: number | null;
}

export function Tabs<T extends string>({ items, value, onChange, label }: { items: TabItem<T>[]; value: T; onChange: (key: T) => void; label: string }) {
  return (
    <div className="tabs" role="tablist" aria-label={label}>
      {items.map(({ key, label: text, icon: Icon, badge }) => (
        <button
          key={key}
          type="button"
          role="tab"
          aria-selected={key === value}
          className={key === value ? "tab active" : "tab"}
          onClick={() => onChange(key)}
        >
          {Icon ? <Icon size={16} aria-hidden="true" /> : null}
          <span>{text}</span>
          {badge ? <span className="tab-badge">{badge}</span> : null}
        </button>
      ))}
    </div>
  );
}

export const HIDDEN_TIP = "Fewer than 5: hidden for privacy";

/** A count the server withheld because it was under 5. */
export function HiddenCount({ side = "top" }: { side?: Side }) {
  return (
    <Tip label={HIDDEN_TIP} side={side}>
      <span className="hidden-count" tabIndex={0} aria-label={HIDDEN_TIP}>
        {"< 5"}
      </span>
    </Tip>
  );
}

/** A row of mutually exclusive choices, for a handful of short options. */
export function Segmented<T extends string>({ value, options, onChange, labelOf, label }: { value: T; options: readonly T[]; onChange: (value: T) => void; labelOf?: (value: T) => string; label: string }) {
  return (
    <div className="segmented" role="radiogroup" aria-label={label}>
      {options.map((option) => (
        <button
          key={option}
          type="button"
          role="radio"
          aria-checked={option === value}
          className={option === value ? "segment active" : "segment"}
          onClick={() => onChange(option)}
        >
          {labelOf ? labelOf(option) : option}
        </button>
      ))}
    </div>
  );
}
