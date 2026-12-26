// Transport for the panel. A client of the existing APIs only: the account
// service's browser-session routes (exchange/refresh/logout), then the app API
// with the account access token. Every permission check is the server's.
//
// The refresh token never reaches this page. The account service keeps it in
// an HttpOnly, Secure, SameSite=Strict cookie that only its /v1/auth/web
// routes receive, so the sign-in outlives the tab and the browser. The page
// holds the short-lived access token (per tab) and gets a new one from that
// cookie. No other request sends a cookie.

const API_BASE = "/api";
const KEY_SESSION = "pd_admin_session";
const KEY_INSTALL = "pd_admin_installation";
const KEY_ROTATION = "pd_admin_rotation";
const REFRESH_LOCK = "pd_admin_refresh";
const REFRESH_MARGIN_MS = 60 * 1000;

export interface PanelConfig {
  available: boolean;
  yandex_client_id: string | null;
  account_base_path: string;
}

export interface Session {
  access: string;
  expiresAt: number;
  nickname: string | null;
}

interface TokenReply {
  status?: string;
  access_token: string;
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

/** "tab" is this tab alone (sessionStorage), "browser" is every tab and survives a restart. */
type Area = "tab" | "browser";

function stored(area: Area, key: string): string | null {
  try {
    return (area === "tab" ? sessionStorage : localStorage).getItem(key);
  } catch {
    return null; // storage blocked
  }
}

function store(area: Area, key: string, value: string | null): void {
  try {
    const target = area === "tab" ? sessionStorage : localStorage;
    if (value === null) target.removeItem(key);
    else target.setItem(key, value);
  } catch {
    /* storage blocked */
  }
}

/** What a tab remembers about its own view (page, range, open groups). */
export const tabStorage = {
  get: (key: string) => stored("tab", key),
  set: (key: string, value: string | null) => store("tab", key, value),
};

let config: PanelConfig | null = null;
let memorySession: Session | null = null;
let memoryInstallation: string | null = null;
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

/** One id per browser, so signing in again continues the same installation. */
export function installationId(): string {
  let id = stored("browser", KEY_INSTALL) ?? memoryInstallation;
  if (!id) id = crypto.randomUUID();
  memoryInstallation = id;
  store("browser", KEY_INSTALL, id);
  return id;
}

/** This tab's access token. It is short-lived; the cookie renews it. */
export function getSession(): Session | null {
  const raw = stored("tab", KEY_SESSION);
  if (raw === null) return memorySession;
  try {
    const parsed = JSON.parse(raw) as Partial<Session> | null;
    if (parsed && typeof parsed.access === "string") {
      return {
        access: parsed.access,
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
  store("tab", KEY_SESSION, null);
}

function saveSession(reply: TokenReply): void {
  const next: Session = {
    access: reply.access_token,
    expiresAt: Date.now() + reply.expires_in * 1000,
    nickname: reply.profile?.nickname ?? getSession()?.nickname ?? null,
  };
  memorySession = next;
  store("tab", KEY_SESSION, JSON.stringify(next));
}

/** One call to the account service's browser-session routes: the only
 * requests that carry the session cookie, and only to this origin. */
async function account<T>(path: string, body: unknown): Promise<T> {
  if (!config) throw new RequestError(0, { detail: "not_configured" });
  const response = await fetch(config.account_base_path + path, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(body),
    credentials: "same-origin",
  });
  const data: unknown = await response.json().catch(() => ({}));
  if (!response.ok) throw new RequestError(response.status, data);
  return data as T;
}

/** Tabs take turns with the cookie: two tabs rotating the same refresh token
 * at once would look like a stolen token and end the session for both. */
function oneTabAtATime<T>(task: () => Promise<T>): Promise<T> {
  const locks: LockManager | undefined = navigator.locks;
  return locks ? (locks.request(REFRESH_LOCK, task) as Promise<T>) : task();
}

/** Trade the Yandex token for an account session. False: no account yet. */
export async function exchangeYandexToken(providerToken: string): Promise<boolean> {
  const reply = await oneTabAtATime(() =>
    account<TokenReply>("/v1/auth/web/yandex/exchange", {
      provider_access_token: providerToken,
      installation_id: installationId(),
    }),
  );
  if (reply.status !== "authenticated") return false;
  store("browser", KEY_ROTATION, null);
  saveSession(reply);
  return true;
}

export async function logout(): Promise<void> {
  try {
    await oneTabAtATime(() => account<unknown>("/v1/auth/web/logout", {}));
  } catch {
    /* best effort: this tab forgets its token either way */
  }
  store("browser", KEY_ROTATION, null);
  clearSession();
}

/** A new access token from the session cookie. The rotation id is kept until
 * the account service answers, so a rotation whose reply was lost (a dropped
 * connection, a closed tab) is replayed by the next attempt, not repeated. */
async function rotate(): Promise<void> {
  const pending = stored("browser", KEY_ROTATION);
  const rotationId = pending ?? crypto.randomUUID();
  if (!pending) store("browser", KEY_ROTATION, rotationId);
  try {
    const reply = await account<TokenReply>("/v1/auth/web/refresh", { rotation_id: rotationId });
    store("browser", KEY_ROTATION, null);
    saveSession(reply);
  } catch (error) {
    // A refusal settles this rotation. Anything else (no connection, a
    // server error, "slow down") may have rotated, so the id stays.
    const settled = error instanceof RequestError && error.status >= 400 && error.status < 500 && error.status !== 429;
    if (settled) store("browser", KEY_ROTATION, null);
    throw error;
  }
}

function refreshSession(): Promise<void> {
  if (!refreshing) {
    refreshing = oneTabAtATime(rotate).finally(() => {
      refreshing = null;
    });
  }
  return refreshing;
}

/** Pick the session up from the cookie: a new tab, a reopened browser.
 * False: this browser is not signed in. */
export async function restoreSession(): Promise<boolean> {
  try {
    await refreshSession();
    return true;
  } catch (error) {
    if (error instanceof RequestError && error.status === 401) return false;
    throw error;
  }
}

/** Refresh, and drop to the sign-in page once the account service says the
 * session is over. Any other failure is passed on: the cookie is still there. */
async function renew(): Promise<void> {
  try {
    await refreshSession();
  } catch (error) {
    if (error instanceof RequestError && error.status === 401) {
      clearSession();
      sessionEnded();
      throw new RequestError(401, { detail: "auth_required" });
    }
    throw error;
  }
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
      await renew();
    } catch (error) {
      if (!getSession()) throw error; // the session is over
      /* otherwise the token may still pass: the call below decides */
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
    await renew();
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
