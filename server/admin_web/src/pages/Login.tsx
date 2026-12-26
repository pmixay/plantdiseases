import type { ReactNode } from "react";
import { Brand, YandexButton } from "../ui/brand";

export interface LoginMessage {
  text: string;
  isError: boolean;
  /** A session exists but cannot be used here: offer a way out of it. */
  canSignOut?: boolean;
}

interface Props {
  canSignIn: boolean;
  message: LoginMessage | null;
  themeButton: ReactNode;
  onSignIn: () => void;
  onSignOut: () => void;
}

export function LoginPage({ canSignIn, message, themeButton, onSignIn, onSignOut }: Props) {
  return (
    <div className="login">
      <div className="login-corner">{themeButton}</div>
      <main className="login-box">
        <h1 className="login-brand">
          <Brand large />
        </h1>
        <YandexButton disabled={!canSignIn} onClick={onSignIn} />
        <p className={message?.isError ? "login-note login-note-error" : "login-note"} role="status">
          {message?.text ?? ""}
        </p>
        {message?.canSignOut ? (
          <button type="button" className="link" onClick={onSignOut}>
            Sign out of this account
          </button>
        ) : null}
      </main>
    </div>
  );
}
