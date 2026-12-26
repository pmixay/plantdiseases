// Wire shapes of the routes the panel calls. Moderation shapes follow
// community_moderation.py; operations shapes follow the /api/admin contract.

export interface StaffRole {
  role: "admin" | "moderator" | "expert" | string;
  scope: string;
}

export interface MeReply {
  available: boolean;
  roles: StaffRole[];
}

export interface AuthorRef {
  nickname?: string | null;
  author_token?: string | null;
}

export type QueueKind = "reports" | "hidden" | "appeals" | "rewards" | "label_review" | "ai_dismissed";

/** Which reports the queue lists: the default hides what the AI pre-check dismissed. */
export type AiFilter = "needs_review" | "all";

export type AiState = "pending" | "no_violation" | "unclear" | "violation" | "error" | "skipped";

/** The AI pre-moderation verdict on a reported item. */
export interface AiVerdict {
  state: AiState;
  reason_code: string | null;
  confidence: number | null;
  summary: string | null;
  used_images: boolean | null;
  judged_at: number | null;
}

export interface QueueItem {
  // reports, hidden
  target_type?: string | null;
  target_id?: string | null;
  post_id?: string | null;
  report_count?: number | null;
  reasons?: string[] | null;
  excerpt?: string | null;
  state?: string | null;
  space?: string | null;
  author?: AuthorRef | null;
  ai?: AiVerdict | null;
  // ai_dismissed
  dismissed_at?: number | null;
  // appeals
  appeal_id?: string | null;
  text?: string | null;
  action?: string | null;
  reason_code?: string | null;
  created_at?: number | null;
  // rewards
  author_token?: string | null;
  nickname?: string | null;
  reason?: string | null;
  // label review
  title?: string | null;
  ai_disease?: string | null;
  ai_confidence?: number | null;
  community_label?: string | null;
  ai_not_helpful?: number | null;
}

export interface QueueReply {
  kind: QueueKind;
  items: QueueItem[];
}

export interface ModAnswer {
  id: string;
  body?: string | null;
  author?: AuthorRef | null;
  state: string;
  is_ai?: boolean;
  diagnosis?: string | null;
  created_at?: number | null;
  verified?: boolean;
}

export interface ModPost {
  id: string;
  state: string;
  locked?: boolean;
  pinned?: boolean;
  space: string;
  title?: string | null;
  body?: string | null;
  author?: AuthorRef | null;
  kind?: string | null;
  created_at?: number | null;
  training_consent?: boolean;
  training_excluded?: boolean;
  media?: { media_id: string }[] | null;
  pending_reports?: { reason: string; count: number; on_answer?: boolean }[] | null;
  answers?: ModAnswer[] | null;
}

export interface SpacesReply {
  items: { slug: string }[];
}

export type PostAction = "remove" | "restore" | "lock" | "unlock" | "pin" | "unpin" | "move";
export type SanctionKind = "warn" | "mute" | "unmute" | "ban" | "unban";

export interface ActorSummary {
  author_token: string;
  nickname?: string | null;
  posts: number;
  posts_removed: number;
  answers: number;
  answers_removed: number;
  active_sanction?: { kind: string; until?: number | null } | null;
  sanctions?: { kind: string; reason_code?: string | null; created_at?: number | null; revoked?: boolean }[] | null;
}

/** A shared community scan as staff see it: no author, no actor id. */
export interface SharedScan {
  public_id: string;
  disease: string | null;
  confidence: number | null;
  species: string | null;
  country: string | null;
  city: string | null;
  /** Thumbnail file name, served at /api/community/thumb/{thumb}. */
  thumb: string | null;
  created_at: number | null;
  /** Pending reports filed by older app versions; null when none. */
  reports: {
    count: number;
    categories: Record<string, number>;
    report_ids: number[];
    first_reported_at: number;
  } | null;
}

export interface SharedScansReply {
  items: SharedScan[];
  next_before?: number | null;
}

export interface AuditItem {
  action_id?: string | number | null;
  action: string;
  target_type?: string | null;
  reason_code?: string | null;
  note?: string | null;
  created_at?: number | null;
  moderator_token?: string | null;
  automatic?: boolean;
  target_token?: string | null;
  post_id?: string | null;
}

export interface AuditReply {
  items: AuditItem[];
  next_before?: number | string | null;
}

export interface RoleHolder {
  nickname?: string | null;
  author_token?: string | null;
  role: string;
  scope: string;
  granted_at?: number | string | null;
}

export interface RolesReply {
  items: RoleHolder[];
}

// ── operations ──────────────────────────────────────────────────────────

export type ComponentState = "up" | "degraded" | "down" | "disabled";
export type ComponentGroup = "models" | "integrations" | "accounts" | "storage" | "runtime";
export type Detail = string | number | boolean | null;

export interface StatusComponent {
  key: string;
  group: ComponentGroup | string;
  name: string;
  state: ComponentState;
  summary: string;
  details: Record<string, Detail>;
}

export interface StatusReply {
  generated_at: number;
  server: { version: string; environment: string; uptime_seconds: number };
  overall: "up" | "degraded" | "down";
  components: StatusComponent[];
}

export interface ErrorFilters {
  days: number;
  stage: string;
  kind: string;
  family: string;
  app_version: string;
  android_api_bucket: string;
  fatal: "" | "true" | "false";
}

export interface ErrorSummary {
  days: number;
  total: number;
  fatal: number;
  by_day: { day: string; total: number; fatal: number }[];
  by_version: { app_version: string | null; n: number }[];
  by_stage_kind: { stage: string | null; kind: string | null; n: number }[];
  by_api: { android_api_bucket: string | null; n: number }[];
  by_family: { family: string | null; n: number }[];
}

export interface ErrorGroup {
  stage: string | null;
  kind: string | null;
  family: string | null;
  app_version: string | null;
  android_api_bucket: string | null;
  fatal: boolean;
  http_status_bucket: string | null;
  n: number;
  first_day: string;
  last_day: string;
}

export interface ErrorReport {
  id: number;
  created_day: string;
  stage: string | null;
  kind: string | null;
  fatal: boolean;
  http_status_bucket: string | null;
  family: string | null;
  app_version: string | null;
  android_api_bucket: string | null;
  breadcrumbs: string[];
}

export interface ErrorReportsReply {
  items: ErrorReport[];
  next_before_id: number | null;
}

export interface ErrorFilterOptions {
  stages: string[];
  kinds: string[];
  families: string[];
  app_versions: string[];
  android_api_buckets: string[];
}

export interface TrainingReply {
  capture_enabled: boolean;
  consent_version: string | number | null;
  retention_days: number | null;
  max_images: number | null;
  healthy_keep_rate: number | null;
  daily_cap_per_class: number | null;
  totals: {
    samples: number;
    images: number;
    by_source: { source: string; n: number }[];
    by_review_status: { status: string; n: number }[];
    by_export_status: { status: string; n: number }[];
  };
  by_day: { day: string; consented_scan: number; feedback_upload: number }[];
  by_class: { predicted_class: string | null; n: number }[];
  by_family: { model_family: string | null; n: number }[];
  by_model_version: { model_version: string | null; n: number }[];
  by_blur: { bucket: string | null; n: number }[];
  by_severity: { severity: string | null; n: number }[];
  feedback: {
    correct: number;
    incorrect: number;
    out_of_head: number;
    corrections: { predicted_class: string | null; corrected_class: string | null; n: number }[];
  };
  receipts: { pending: number; available: number; no_sample: number; updated: number; consumed: number };
}

export type LimitState = "ok" | "warning" | "exhausted" | "down" | "unknown" | "disabled";

export interface LimitItem {
  key: string;
  service: string;
  name: string;
  kind: "budget" | "quota" | "rate" | "cap" | "concurrency" | "status" | "usage" | string;
  window: "day" | "second" | "request" | "concurrent" | "session" | "now" | "5h" | "week" | "month" | "total" | string;
  limit: number | null;
  used: number | null;
  remaining: number | null;
  unit: string;
  resets_at: number | null;
  state: LimitState;
  source: "config" | "live" | "account_service" | "upstream_headers" | "gateway" | string;
  updated_at: number | null;
  details: Record<string, Detail>;
}

export interface LimitsReply {
  generated_at: number;
  items: LimitItem[];
}

export interface SubscriptionsReply {
  available: boolean;
  billing_enabled: boolean;
  total: number;
  by_state: { state: string; n: number }[];
  by_plan: { plan: string; n: number }[];
  new_by_day: { day: string; n: number }[];
}

// ── staff plan grants (/api/admin/subscriptions/...) ────────────────────
// Plus or Pro an admin gives a member by hand, apart from store purchases.

export type Plan = "free" | "plus" | "pro";
export type GrantPlan = "plus" | "pro";
export type PlanSource = "free" | "rustore" | "staff_grant" | "yookassa";

export interface PlanGrant {
  plan: GrantPlan;
  granted_at: string;
  expires_at: string;
  note: string;
  granted_by: AuthorRef | null;
  revoked_at: string | null;
  revoked_by: AuthorRef | null;
  revoke_note: string | null;
  active: boolean;
}

export interface PlanGrantItem extends AuthorRef {
  plan: GrantPlan;
  granted_at: string;
  expires_at: string;
  note: string;
  granted_by: AuthorRef | null;
}

export interface PlanGrantsReply {
  available: boolean;
  reason: string | null;
  items: PlanGrantItem[];
}

export interface PlanMemberReply {
  available: boolean;
  reason: string | null;
  member?: AuthorRef;
  plan?: Plan;
  source?: PlanSource;
  valid_until?: string | null;
  purchase?: { plan: Plan; status: string; valid_until: string | null };
  grant?: PlanGrant | null;
  history?: PlanGrant[];
}

/** A member by author token or by nickname: exactly one is set. */
export interface PlanTarget {
  author_token?: string;
  nickname?: string;
}

export interface PlanGrantBody extends PlanTarget {
  plan: GrantPlan;
  days?: number;
  expires_at?: string;
  note: string;
}

export interface PlanRevokeBody extends PlanTarget {
  note: string;
}

export interface PlanChangeReply {
  available: boolean;
  ok: boolean;
  reason?: string | null;
}

// ── usage metrics (server/routes_admin_usage.py) ────────────────────────
// Every list is oldest day first and zero-filled. Geo and the per-country
// disease cells withhold counts under 5: the value is null and `hidden` is true.

export interface UsageReply {
  days: number;
  by_day: { day: string; active: number; guests: number; accounts: number; account_share: number; installs: number }[];
  wau: { week: string; active: number }[];
  mau: { month: string; active: number }[];
  versions: { app_version: string; active: number; share: number }[];
  versions_by_day: { day: string; versions: Record<string, number> }[];
  android_api: { bucket: string; n: number }[];
  freq7: { days_active: number; n: number }[];
  freq28: { days_active: number; n: number }[];
  opens_prev_day: { bucket: string; n: number }[];
  installs_by_version: { app_version: string; n: number }[];
  locale: { locale: string; n: number }[];
  accounts_active: { d1: number; d7: number; d30: number; history: { day: string; d1: number; d7: number; d30: number }[] };
  signups_by_day: { day: string; n: number }[];
}

export interface ScansReply {
  days: number;
  by_day: { day: string; server: number; aqua: number; diagnosed: number; abstained: number; failed: number }[];
  outcomes: { outcome: string; n: number }[];
  abstention_reasons: { reason: string; n: number }[];
  families: { family: string; n: number }[];
  fallbacks: { reason: string; n: number }[];
  callers: { caller: string; n: number }[];
  confidence: { bucket: string; n: number }[];
  latency: { bucket: string; n: number }[];
  cache_hit_rate: number | null;
  species_resolved_rate: number | null;
  conformal_sizes: { size: string | number; n: number }[];
  versions: { app_version: string; n: number }[];
  identify: {
    by_day: { day: string; n: number }[];
    outcomes: { outcome: string; n: number }[];
    organs: { organ: string; n: number }[];
  };
}

export interface DiseasesReply {
  days: number;
  classes: { class: string; server: number; aqua: number; total: number; share: number }[];
  by_day: { day: string; classes: Record<string, number> }[];
  by_family: { family: string; classes: Record<string, number> }[];
  confidence_by_class: { class: string; buckets: Record<string, number> }[];
  by_country: { country: string; top: { class: string; n: number | null; hidden?: boolean }[] }[];
  top_species: { species: string; class: string; n: number }[];
}

export interface GeoCountry {
  country: string;
  active: number | null;
  installs: number | null;
  scans: number | null;
  share: number | null;
  hidden?: boolean;
}

export interface GeoRegion {
  country: string;
  region: string;
  active: number | null;
  installs: number | null;
  scans: number | null;
  hidden?: boolean;
}

export interface GeoReply {
  days: number;
  available: boolean;
  countries: GeoCountry[];
  regions: GeoRegion[];
  unknown_share: number | null;
  /** The DB-IP licence notice, when the server sends it. */
  attribution?: string | null;
}

export interface CommunityDay {
  day: string;
  posts: number;
  answers: number;
  likes: number;
  reactions: number;
  reports: number;
  follows: number;
  shared_scans: number;
  active_authors: number;
}

export interface CommunityReply {
  days: number;
  by_day: CommunityDay[];
  totals: Partial<Record<Exclude<keyof CommunityDay, "day">, number>> & Record<string, number | undefined>;
  by_space: { space: string; posts: number; answers: number }[];
  by_kind: { kind: string; n: number }[];
  mod_actions: { action: string; n: number }[];
}
