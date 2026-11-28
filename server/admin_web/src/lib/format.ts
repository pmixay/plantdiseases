const DATE_TIME = new Intl.DateTimeFormat("en-GB", {
  day: "2-digit",
  month: "short",
  year: "numeric",
  hour: "2-digit",
  minute: "2-digit",
});
const DAY = new Intl.DateTimeFormat("en-GB", { day: "numeric", month: "short", timeZone: "UTC" });
const NUMBER = new Intl.NumberFormat("en-GB");
const COMPACT = new Intl.NumberFormat("en-GB", { notation: "compact", maximumFractionDigits: 1 });

/** Unix seconds, or an ISO string, as a local date and time. */
export function when(value: number | string | null | undefined): string {
  if (value === null || value === undefined || value === "" || value === 0) return "";
  const date = typeof value === "number" ? new Date(value * 1000) : new Date(value);
  return Number.isNaN(date.getTime()) ? String(value) : DATE_TIME.format(date);
}

/** "2026-11-28" as "28 Nov". */
export function dayLabel(day: string): string {
  const date = new Date(day + "T00:00:00Z");
  return Number.isNaN(date.getTime()) ? day : DAY.format(date);
}

export function count(value: number | null | undefined): string {
  return value === null || value === undefined ? "-" : NUMBER.format(value);
}

export function compact(value: number): string {
  return Math.abs(value) < 10000 ? NUMBER.format(value) : COMPACT.format(value);
}

export function percent(part: number, whole: number): string {
  if (!whole) return "0%";
  const value = (part / whole) * 100;
  return (value > 0 && value < 1 ? "<1" : String(Math.round(value))) + "%";
}

export function duration(seconds: number): string {
  const s = Math.max(0, Math.floor(seconds));
  const days = Math.floor(s / 86400);
  const hours = Math.floor((s % 86400) / 3600);
  const minutes = Math.floor((s % 3600) / 60);
  if (days) return `${days} d ${hours} h`;
  if (hours) return `${hours} h ${minutes} min`;
  if (minutes) return `${minutes} min`;
  return `${s} s`;
}

/** Seconds from now until a unix time, as "in 3 h 12 min". */
export function until(unixSeconds: number, nowMs: number = Date.now()): string {
  const left = unixSeconds - nowMs / 1000;
  return left <= 0 ? "now" : "in " + duration(left);
}

/** snake_case or kebab-case as words: "dangerous_advice" reads "Dangerous advice". */
export function words(value: string | null | undefined): string {
  if (!value) return "";
  const text = value.replace(/[_-]+/g, " ").trim();
  return text.charAt(0).toUpperCase() + text.slice(1);
}

export function orUnknown(value: string | null | undefined): string {
  return value === null || value === undefined || value === "" ? "unknown" : value;
}

export function detailText(value: string | number | boolean | null): string {
  if (value === null) return "none";
  if (typeof value === "boolean") return value ? "yes" : "no";
  if (typeof value === "number") return NUMBER.format(value);
  return value;
}
