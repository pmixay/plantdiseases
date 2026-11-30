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

/** A 0..1 fraction as a whole percent; "-" when there is none. */
export function rate(value: number | null | undefined): string {
  if (value === null || value === undefined || Number.isNaN(value)) return "-";
  const pct = value * 100;
  return (pct > 0 && pct < 1 ? "<1" : String(Math.round(pct))) + "%";
}

const MONTH = new Intl.DateTimeFormat("en-GB", { month: "short", year: "numeric", timeZone: "UTC" });

/** A week or month key as a short label: "2026-W47" reads "W47", "2026-11" reads "Nov 2026". */
export function periodLabel(value: string): string {
  if (/^\d{4}-\d{2}-\d{2}$/.test(value)) return dayLabel(value);
  const week = /^\d{4}-W(\d{1,2})$/.exec(value);
  if (week) return "W" + week[1];
  if (/^\d{4}-\d{2}$/.test(value)) {
    const date = new Date(value + "-01T00:00:00Z");
    return Number.isNaN(date.getTime()) ? value : MONTH.format(date);
  }
  return value;
}

let regionNames: Intl.DisplayNames | null = null;
try {
  regionNames = new Intl.DisplayNames(["en"], { type: "region" });
} catch {
  regionNames = null;
}

/** True for an ISO 3166-1 alpha-2 code; anything else is an unknown location. */
export function isCountryCode(code: string | null | undefined): code is string {
  return typeof code === "string" && /^[A-Za-z]{2}$/.test(code) && code.toUpperCase() !== "ZZ";
}

/** "RU" reads "Russia"; an empty or unknown code reads "Unknown location". */
export function countryName(code: string | null | undefined): string {
  if (!isCountryCode(code)) return "Unknown location";
  const upper = code.toUpperCase();
  if (upper === "XK") return "Kosovo";
  try {
    return regionNames?.of(upper) ?? upper;
  } catch {
    return upper;
  }
}

/** A day count as "1 day" or "30 days". */
export function daysText(days: number): string {
  return days === 1 ? "1 day" : `${count(days)} days`;
}
