// The admin-only operations routes under /api/admin.
import { api, type Query } from "./http";
import type {
  ErrorFilterOptions,
  ErrorFilters,
  ErrorGroup,
  ErrorReportsReply,
  ErrorSummary,
  LimitsReply,
  PlanChangeReply,
  PlanGrantBody,
  PlanGrantsReply,
  PlanMemberReply,
  PlanRevokeBody,
  PlanTarget,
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

export const planGrants = () => api<PlanGrantsReply>("/admin/subscriptions/grants");

export const planMember = (target: PlanTarget) =>
  api<PlanMemberReply>("/admin/subscriptions/member", {
    query: { author_token: target.author_token, nickname: target.nickname },
  });

// A write the server could not pass on (no account service) answers 200 with
// ok false: report it as a refusal, not as done.
async function planChange(path: string, body: PlanGrantBody | PlanRevokeBody): Promise<PlanChangeReply> {
  const reply = await api<PlanChangeReply>(path, { method: "POST", body });
  if (!reply.ok) throw new Error("the account service is not set up on this server");
  return reply;
}

export const grantPlan = (body: PlanGrantBody) => planChange("/admin/subscriptions/grant", body);

export const revokePlan = (body: PlanRevokeBody) => planChange("/admin/subscriptions/revoke", body);
