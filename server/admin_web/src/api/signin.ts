// Yandex ID implicit flow: the token arrives in the URL fragment, is checked
// against the state this tab made, and the fragment is wiped at once.
import { exchangeYandexToken, tabStorage, type PanelConfig } from "./http";

const YANDEX_AUTHORIZE = "https://oauth.yandex.ru/authorize";
const KEY_STATE = "pd_admin_oauth_state";

function randomHex(bytes: number): string {
  const values = crypto.getRandomValues(new Uint8Array(bytes));
  return Array.from(values, (b) => b.toString(16).padStart(2, "0")).join("");
}

export function startSignIn(config: PanelConfig): void {
  if (!config.yandex_client_id) return;
  const state = randomHex(16);
  tabStorage.set(KEY_STATE, state);
  const query = new URLSearchParams({
    response_type: "token",
    client_id: config.yandex_client_id,
    redirect_uri: window.location.origin + import.meta.env.BASE_URL,
    state,
  });
  window.location.assign(YANDEX_AUTHORIZE + "?" + query.toString());
}

export type SignInResult = "none" | "signed_in" | "bad_state" | "no_account";

export async function finishSignIn(): Promise<SignInResult> {
  const hash = window.location.hash.replace(/^#/, "");
  if (!hash) return "none";
  const params = new URLSearchParams(hash);
  window.history.replaceState(null, "", window.location.pathname);
  const token = params.get("access_token");
  if (!token) return "none";
  const expected = tabStorage.get(KEY_STATE);
  tabStorage.set(KEY_STATE, null);
  if (!expected || params.get("state") !== expected) return "bad_state";
  return (await exchangeYandexToken(token)) ? "signed_in" : "no_account";
}
