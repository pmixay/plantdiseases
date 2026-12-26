// Pieces the usage-metrics pages share: the range header and bucket order.
import type { ReactNode } from "react";
import type { BarRow } from "../charts";
import { words } from "../lib/format";
import { RANGES, rangeLabel, type Range } from "../lib/range";
import { Segmented } from "../ui/controls";
import { PageHeader, Refresh } from "../ui/layout";

export function MetricsHeader({
  title,
  subtitle,
  range,
  onRange,
  loading,
  onRefresh,
  children,
}: {
  title: string;
  subtitle?: string;
  range: Range;
  onRange: (range: Range) => void;
  loading: boolean;
  onRefresh: () => void;
  children?: ReactNode;
}) {
  return (
    <PageHeader title={title} subtitle={subtitle}>
      {children}
      <Segmented value={range} options={RANGES} onChange={onRange} labelOf={rangeLabel} label="Range" />
      <Refresh loading={loading} onClick={onRefresh} />
    </PageHeader>
  );
}

export const CONFIDENCE_ORDER = ["<50", "50-70", "70-85", "85-95", "95+"];
export const LATENCY_ORDER = ["<1s", "1-2s", "2-4s", "4-8s", "8s+"];
export const OPENS_ORDER = ["1", "2-3", "4-6", "7-10", "11+"];
export const SIZE_ORDER = ["1", "2", "3+"];

/** Rows in a known bucket order; buckets the order does not know go last. */
export function inOrder<T>(rows: T[], order: string[], keyOf: (row: T) => string): T[] {
  const rank = (row: T) => {
    const index = order.indexOf(keyOf(row));
    return index < 0 ? order.length : index;
  };
  return [...rows].sort((a, b) => rank(a) - rank(b));
}

/** "70-85" reads "70-85%", "95+" reads "95%+". */
export function confidenceLabel(bucket: string): string {
  if (/^\d+\+$/.test(bucket)) return bucket.slice(0, -1) + "%+";
  return /\d$/.test(bucket) ? bucket + "%" : bucket;
}

export function bars<T>(rows: T[], labelOf: (row: T) => string, valueOf: (row: T) => number): BarRow[] {
  return rows.map((row) => ({ label: labelOf(row), value: valueOf(row) }));
}

/** "leaf_spot" reads "Leaf spot"; the empty key reads "Unknown". */
export function nameOf(value: string | null | undefined): string {
  return value ? words(value) : "Unknown";
}

export function sum(values: number[]): number {
  return values.reduce((total, value) => total + value, 0);
}

export function last<T>(rows: T[]): T | undefined {
  return rows[rows.length - 1];
}

/** "+12%" or "-4%" from a to b; empty when there is nothing to compare. */
export function change(previous: number | undefined, current: number | undefined): string {
  if (previous === undefined || current === undefined || previous <= 0) return "";
  const value = Math.round(((current - previous) / previous) * 100);
  return (value > 0 ? "+" : "") + value + "%";
}
