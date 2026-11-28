// The admin-only operations routes under /api/admin.
import { api, type Query } from "./http";
import type {
  ErrorFilterOptions,
  ErrorFilters,
  ErrorGroup,
  ErrorReportsReply,
  ErrorSummary,
  LimitsReply,
  StatusReply,
  SubscriptionsReply,
  TrainingReply,
} from "./types";

function errorQuery(filters: ErrorFilters): Query {
  return {
    days: filters.days,
    stage: filters.stage,
    kind: filters.kind,
    family: filters.family,
    app_version: filters.app_version,
    android_api_bucket: filters.android_api_bucket,
    fatal: filters.fatal,
  };
}

export const status = () => api<StatusReply>("/admin/status");

export const errorSummary = (filters: ErrorFilters) =>
  api<ErrorSummary>("/admin/errors/summary", { query: errorQuery(filters) });

export const errorGroups = (filters: ErrorFilters) =>
  api<{ items: ErrorGroup[] }>("/admin/errors/groups", { query: errorQuery(filters) });

export const errorReports = (filters: ErrorFilters, limit: number, beforeId: number | null) =>
  api<ErrorReportsReply>("/admin/errors/reports", {
    query: { ...errorQuery(filters), limit, before_id: beforeId },
  });

export const errorFilterOptions = (days: number) =>
  api<ErrorFilterOptions>("/admin/errors/filters", { query: { days } });

export const training = (days: number) => api<TrainingReply>("/admin/training", { query: { days } });

export const limits = () => api<LimitsReply>("/admin/limits");

export const subscriptions = () => api<SubscriptionsReply>("/admin/subscriptions");
