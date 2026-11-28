// The usage-metrics routes under /api/admin (admin role only). Each takes the
// range in days, 1 to 465. Shapes: docs/USAGE_METRICS.md section 6.
import { api } from "./http";
import type { CommunityReply, DiseasesReply, GeoReply, ScansReply, UsageReply } from "./types";

export const usage = (days: number) => api<UsageReply>("/admin/usage", { query: { days } });

export const scans = (days: number) => api<ScansReply>("/admin/scans", { query: { days } });

export const diseases = (days: number) => api<DiseasesReply>("/admin/diseases", { query: { days } });

export const geo = (days: number) => api<GeoReply>("/admin/geo", { query: { days } });

export const community = (days: number) => api<CommunityReply>("/admin/community", { query: { days } });
