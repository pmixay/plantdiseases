// The staff routes under /api/community/admin, one function per call.
import { api, publicApi } from "./http";
import type {
  ActorSummary,
  AiFilter,
  AuditReply,
  MeReply,
  ModPost,
  PostAction,
  QueueKind,
  QueueReply,
  RolesReply,
  SanctionKind,
  SharedScansReply,
  SpacesReply,
} from "./types";

const id = encodeURIComponent;

export const me = () => api<MeReply>("/community/admin/me");

export const queue = (kind: QueueKind, ai: AiFilter = "needs_review") =>
  api<QueueReply>("/community/admin/queue", { query: { kind, ai: kind === "reports" ? ai : undefined } });

export const post = (postId: string) => api<ModPost>(`/community/admin/posts/${id(postId)}`);

export const spaces = () => publicApi<SpacesReply>("/community/spaces");

export interface PostActionBody {
  action: PostAction;
  reason_code: string | null;
  note: string | null;
  space: string | null;
}

export const postAction = (postId: string, body: PostActionBody) =>
  api<unknown>(`/community/admin/posts/${id(postId)}/action`, { method: "POST", body });

export const excludeFromTraining = (postId: string) =>
  api<unknown>(`/community/admin/posts/${id(postId)}/exclude-training`, { method: "POST" });

export const banImage = (mediaId: string) =>
  api<unknown>("/community/admin/images/ban", { method: "POST", body: { media_id: mediaId } });

export const removeAnswer = (answerId: string, reasonCode: string) =>
  api<unknown>(`/community/admin/answers/${id(answerId)}/action`, {
    method: "POST",
    body: { action: "remove", reason_code: reasonCode },
  });

export const restoreAnswer = (answerId: string) =>
  api<unknown>(`/community/admin/answers/${id(answerId)}/action`, {
    method: "POST",
    body: { action: "restore" },
  });

export const verifyAnswer = (answerId: string, verified: boolean) =>
  api<unknown>(`/community/admin/answers/${id(answerId)}/verify`, { method: "POST", body: { verified } });

export const dismissReports = (targetType: string, targetId: string) =>
  api<unknown>("/community/admin/reports/dismiss", {
    method: "POST",
    body: { target_type: targetType, target_id: targetId },
  });

/** Put reports the AI pre-check dismissed back into the reports queue. */
export const reopenReports = (targetType: string, targetId: string) =>
  api<unknown>("/community/admin/reports/reopen", {
    method: "POST",
    body: { target_type: targetType, target_id: targetId },
  });

export const resolveAppeal = (appealId: string, decision: "uphold" | "overturn") =>
  api<unknown>(`/community/admin/appeals/${id(appealId)}/resolve`, { method: "POST", body: { decision } });

export const actor = (authorToken: string) => api<ActorSummary>(`/community/admin/actors/${id(authorToken)}`);

export interface SanctionBody {
  kind: SanctionKind;
  reason_code: string | null;
  hours: number | null;
  note: string | null;
}

export const sanction = (authorToken: string, body: SanctionBody) =>
  api<unknown>(`/community/admin/actors/${id(authorToken)}/sanction`, { method: "POST", body });

export const removeAvatar = (authorToken: string, banImageToo: boolean) =>
  api<unknown>(`/community/admin/actors/${id(authorToken)}/avatar/remove`, {
    method: "POST",
    body: { ban_image: banImageToo },
  });

export const setDiscountFrozen = (authorToken: string, frozen: boolean) =>
  api<unknown>(`/community/admin/actors/${id(authorToken)}/rewards`, { method: "POST", body: { frozen } });

export const audit = (before: number | string | null) =>
  api<AuditReply>("/community/admin/audit", { query: { limit: 100, before } });

export const roleHolders = () => api<RolesReply>("/community/admin/roles");

export interface RoleChangeBody {
  author_token: string;
  role: "moderator" | "expert";
  scope: string;
  grant: boolean;
}

export const changeRole = (body: RoleChangeBody) =>
  api<unknown>("/community/admin/roles", { method: "POST", body });

// Shared community scans: recent ones, those older app versions reported, take-down.
export const sharedScans = (before: number | null, publicId: string) =>
  api<SharedScansReply>("/community/admin/scans", {
    query: { limit: 24, before, public_id: publicId.trim() || null },
  });

export const reportedScans = () => api<SharedScansReply>("/community/admin/scans/reports", { query: { limit: 50 } });

export const removeScan = (publicId: string, reason: string) =>
  api<unknown>(`/community/admin/scans/${id(publicId)}/remove`, { method: "POST", body: { reason } });

/** Keep the scan: close one of its pending reports. */
export const dismissScanReport = (reportId: number) =>
  api<unknown>(`/community/admin/scans/reports/${reportId}/resolve`, { method: "POST", body: { action: "dismiss" } });
