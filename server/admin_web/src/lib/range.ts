// The range the usage-metrics pages share. One choice for the whole tab: it is
// kept in sessionStorage, so moving between pages keeps it and a new tab
// starts at 30 days.
import { useCallback, useState } from "react";
import { tabStorage } from "../api/http";

export const RANGES = ["7", "30", "90", "365", "465"] as const;
export type Range = (typeof RANGES)[number];
const KEY = "pd_admin_range";
const DEFAULT: Range = "30";

function saved(): Range {
  const value = tabStorage.get(KEY);
  return (RANGES as readonly string[]).includes(value ?? "") ? (value as Range) : DEFAULT;
}

export function rangeLabel(range: Range): string {
  return range + " days";
}

export function useRange(): [number, Range, (range: Range) => void] {
  const [range, setRange] = useState<Range>(saved);
  const choose = useCallback((next: Range) => {
    tabStorage.set(KEY, next);
    setRange(next);
  }, []);
  return [Number(range), range, choose];
}
