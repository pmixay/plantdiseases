// What the caller's roles allow, mirroring can_act / scopes_for in
// server/account_roles.py and the checks in server/routes_moderation.py.
// This only decides what the panel offers: the server stays authoritative.
import type { QueueKind, StaffRole } from "../api/types";

export interface Access {
  roles: StaffRole[];
  admin: boolean;
  /** A moderator of any scope (or an admin). */
  moderator: boolean;
  /** A forum-wide moderator, scope "*" (or an admin). */
  globalModerator: boolean;
  /** An expert of any scope (or an admin). */
  expert: boolean;
  canModerate(space: string | null | undefined): boolean;
  canVerify(space: string | null | undefined): boolean;
  queues: QueueKind[];
}

function canAct(roles: StaffRole[], allowed: string, space: string | null | undefined): boolean {
  return roles.some(
    (item) =>
      item.role === "admin" ||
      (item.role === allowed && (item.scope === "*" || space == null || item.scope === space)),
  );
}

export function accessOf(roles: StaffRole[]): Access {
  const admin = roles.some((item) => item.role === "admin");
  const moderator = canAct(roles, "moderator", null);
  const globalModerator = admin || roles.some((item) => item.role === "moderator" && item.scope === "*");
  const expert = canAct(roles, "expert", null);
  const queues: QueueKind[] = [];
  if (moderator) queues.push("reports");
  // Reports the AI pre-check dismissed: forum-wide moderators and admins.
  if (globalModerator) queues.push("ai_dismissed");
  if (moderator) queues.push("hidden", "appeals");
  if (globalModerator) queues.push("rewards");
  if (expert) queues.push("label_review");
  return {
    roles,
    admin,
    moderator,
    globalModerator,
    expert,
    canModerate: (space) => canAct(roles, "moderator", space),
    canVerify: (space) => canAct(roles, "expert", space),
    queues,
  };
}

export function rolesLabel(roles: StaffRole[]): string {
  return roles.map((item) => (item.scope === "*" ? item.role : item.role + ": " + item.scope)).join(", ");
}
