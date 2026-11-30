// Transport for the panel. A client of the existing APIs only: the account
// service's exchange/refresh/logout, then the app API with the account access
// token. Every permission check is the server's. The session lives in this
// tab's sessionStorage and no cookie is ever sent.

const API_BASE = "/api";
const KEY_SESSION = "pd_admin_session";
const KEY_INSTALL = "pd_admin_installation";
const REFRESH_MARGIN_MS = 60 * 1000;

export interface PanelConfig {
  available: boolean;
  yandex_client_id: string | null;
  account_base_path: string;
}

export interface Session {
  access: string;
  refresh: string;
  expiresAt: number;
  nickname: string | null;
}

interface TokenReply {
  status?: string;
  access_token: string;
  refresh_token: string;
  expires_in: number;
  profile?: { nickname?: string | null } | null;
}

export class RequestError extends Error {
  readonly status: number;

  constructor(status: number, data: unknown) {
    super(RequestError.text(status, data));
    this.name = "RequestError";
    this.status = status;
  }

  private static text(status: number, data: unknown): string {
    if (data && typeof data === "object") {
      const record = data as Record<string, unknown>;
      const detail = record.detail;
      if (typeof detail === "string") return known(detail);
      if (Array.isArray(detail)) {
        // FastAPI validation errors: [{loc, msg, ...}]
        const parts = detail
          .map((item) => {
            if (!item || typeof item !== "object") return "";
            const entry = item as Record<string, unknown>;
            const loc = Array.isArray(entry.loc) ? entry.loc.filter((part) => part !== "body").join(".") : "";
            const msg = typeof entry.msg === "string" ? entry.msg : "";
            return loc && msg ? loc + ": " + msg : msg || loc;
          })
          .filter(Boolean);
        if (parts.length) return parts.join("; ");
      }
      if (detail && typeof detail === "object") {
        const code = (detail as Record<string, unknown>).code;
        if (typeof code === "string") return known(code);
      }
      const error = record.error;
      if (error && typeof error === "object") {
        const code = (error as Record<string, unknown>).code;
        if (typeof code === "string") return known(code);
      }
    }
    return String(status);
  }
}

/** A readable sentence for the codes the moderation routes answer with. */
const ERROR_TEXT: Record<string, string> = {
  invalid_reason: "Choose a reason first",
  invalid_duration: "Choose a valid duration",
  invalid_action: "That action is not available",
  forbidden: "Your role does not allow this",
  global_moderator_required: "Only a forum-wide moderator or an admin can do this",
  already_removed: "It is already removed",
  not_removed: "It is not removed, so there is nothing to restore",
  self_target: "You cannot do this to yourself",
  no_active_sanction: "The member has no active sanction of that kind",
  post_not_found: "The post was not found",
  answer_not_found: "The answer was not found",
  actor_not_found: "The member was not found",
  avatar_not_found: "The member has no profile photo",
  appeal_resolved: "The appeal is already resolved",
  same_moderator: "Another moderator must decide this appeal",
  nothing_to_reopen: "There is nothing to reopen",
  roles_unavailable: "The account service is unavailable, try again",
  auth_required: "Sign in again",
};

function known(code: string): string {
  return ERROR_TEXT[code] ?? code;
}

export function errorText(error: unknown): string {
  return error instanceof Error ? error.message : String(error);
}

function stored(key: string): string | null {
  try {
    return sessionStorage.getItem(key);
  } catch {
    return null; // storage blocked: the session lasts until reload
  }
}

function store(key: string, value: string | null): void {
  try {
    if (value === null) sessionStorage.removeItem(key);
    else sessionStorage.setItem(key, value);
  } catch {
    /* storage blocked */
  }
}

export const tabStorage = { get: stored, set: store };

let config: PanelConfig | null = null;
let memorySession: Session | null = null;
let refreshing: Promise<void> | null = null;
let sessionEnded: () => void = () => undefined;

export async function loadConfig(): Promise<PanelConfig> {
  const response = await fetch(import.meta.env.BASE_URL + "config.json", { credentials: "omit" });
  config = (await response.json()) as PanelConfig;
  return config;
}

/** Called when a refresh is refused: the shell drops back to the sign-in page. */
export function onSessionEnded(handler: () => void): void {
  sessionEnded = handler;
}

export function installationId(): string {
  let id = stored(KEY_INSTALL);
  if (!id) {
    id = crypto.randomUUID();
    store(KEY_INSTALL, id);
  }
  return id;
}

export function getSession(): Session | null {
  const raw = stored(KEY_SESSION);
  if (raw === null) return memorySession;
  try {
    const parsed = JSON.parse(raw) as Partial<Session> | null;
    if (parsed && typeof parsed.access === "string" && typeof parsed.refresh === "string") {
      return {
        access: parsed.access,
        refresh: parsed.refresh,
        expiresAt: Number(parsed.expiresAt) || 0,
        nickname: typeof parsed.nickname === "string" ? parsed.nickname : null,
      };
    }
  } catch {
    /* fall through */
  }
  return null;
}

export function clearSession(): void {
  memorySession = null;
  store(KEY_SESSION, null);
}

function saveSession(reply: TokenReply): void {
  const next: Session = {
    access: reply.access_token,
    refresh: reply.refresh_token,
    expiresAt: Date.now() + reply.expires_in * 1000,
    nickname: reply.profile?.nickname ?? getSession()?.nickname ?? null,
  };
  memorySession = next;
  store(KEY_SESSION, JSON.stringify(next));
}

async function account<T>(path: string, body: unknown): Promise<T> {
  if (!config) throw new RequestError(0, { detail: "not_configured" });
  const response = await fetch(config.account_base_path + path, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(body),
    credentials: "omit",
  });
  const data: unknown = await response.json().catch(() => ({}));
  if (!response.ok) throw new RequestError(response.status, data);
  return data as T;
}

/** Trade the Yandex token for an account session. False: no account yet. */
export async function exchangeYandexToken(providerToken: string): Promise<boolean> {
  const reply = await account<TokenReply>("/v1/auth/yandex/exchange", {
    provider_access_token: providerToken,
    installation_id: installationId(),
  });
  if (reply.status !== "authenticated") return false;
  saveSession(reply);
  return true;
}

export async function logout(): Promise<void> {
  const current = getSession();
  if (current) {
    try {
      await account<unknown>("/v1/auth/logout", { refresh_token: current.refresh });
    } catch {
      /* best effort */
    }
  }
  clearSession();
}

function refreshSession(): Promise<void> {
  if (!refreshing) {
    refreshing = (async () => {
      const current = getSession();
      if (!current) throw new RequestError(401, { detail: "auth_required" });
      const reply = await account<TokenReply>("/v1/auth/refresh", {
        refresh_token: current.refresh,
        rotation_id: crypto.randomUUID(),
      });
      saveSession(reply);
    })().finally(() => {
      refreshing = null;
    });
  }
  return refreshing;
}

export type Query = Record<string, string | number | boolean | null | undefined>;

interface Options {
  method?: "GET" | "POST";
  body?: unknown;
  query?: Query;
}

function withQuery(path: string, query?: Query): string {
  if (!query) return path;
  const params = new URLSearchParams();
  for (const [name, value] of Object.entries(query)) {
    if (value === null || value === undefined || value === "") continue;
    params.set(name, String(value));
  }
  const text = params.toString();
  return text ? path + "?" + text : path;
}

/** One authorised call to the app API; refreshes the session once on a 401. */
export async function api<T>(path: string, options: Options = {}): Promise<T> {
  let current = getSession();
  if (!current) throw new RequestError(401, { detail: "auth_required" });
  if (Date.now() > current.expiresAt - REFRESH_MARGIN_MS) {
    try {
      await refreshSession();
    } catch {
      /* the call below answers 401 and decides */
    }
    current = getSession() ?? current;
  }
  const url = API_BASE + withQuery(path, options.query);
  const hasBody = options.body !== undefined;
  const send = (token: string) =>
    fetch(url, {
      method: options.method ?? "GET",
      headers: {
        Authorization: "Bearer " + token,
        ...(hasBody ? { "Content-Type": "application/json" } : {}),
      },
      body: hasBody ? JSON.stringify(options.body) : undefined,
      credentials: "omit",
    });
  let response = await send(current.access);
  if (response.status === 401) {
    try {
      await refreshSession();
    } catch {
      clearSession();
      sessionEnded();
      throw new RequestError(401, { detail: "auth_required" });
    }
    response = await send(getSession()?.access ?? "");
  }
  const data: unknown = await response.json().catch(() => ({}));
  if (!response.ok) throw new RequestError(response.status, data);
  return data as T;
}

/** A public read (no token), for routes the app also reads signed out. */
export async function publicApi<T>(path: string): Promise<T> {
  const response = await fetch(API_BASE + path, { credentials: "omit" });
  const data: unknown = await response.json().catch(() => ({}));
  if (!response.ok) throw new RequestError(response.status, data);
  return data as T;
}

export function mediaUrl(mediaId: string): string {
  return API_BASE + "/community/media/" + encodeURIComponent(mediaId);
}
