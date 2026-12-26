import { useCallback, useEffect, useMemo, useState } from "react";
import { LogOut, Moon, Sun } from "lucide-react";
import {
  clearSession,
  errorText,
  getSession,
  loadConfig,
  logout,
  onSessionEnded,
  RequestError,
  restoreSession,
  tabStorage,
  type PanelConfig,
} from "./api/http";
import * as moderation from "./api/moderation";
import { finishSignIn, startSignIn } from "./api/signin";
import type { QueueKind, StaffRole } from "./api/types";
import { accessOf, rolesLabel, type Access } from "./lib/roles";
import { useTheme } from "./lib/theme";
import { allowedPages, NAV, type PageKey } from "./nav";
import { AuditPage } from "./pages/Audit";
import { CommunityPage } from "./pages/Community";
import { DiseasesPage } from "./pages/Diseases";
import { ErrorsPage } from "./pages/Errors";
import { GeoPage } from "./pages/Geo";
import { LimitsPage } from "./pages/Limits";
import { LoginPage, type LoginMessage } from "./pages/Login";
import { MemberPage } from "./pages/Member";
import { OverviewPage } from "./pages/Overview";
import { PostReviewPage } from "./pages/PostReview";
import { QueuesPage } from "./pages/Queues";
import { RolesPage } from "./pages/Roles";
import { SharedScansPage } from "./pages/SharedScans";
import { ScansPage } from "./pages/Scans";
import { StatusPage } from "./pages/Status";
import { SubscriptionsPage } from "./pages/Subscriptions";
import { TrainingPage } from "./pages/Training";
import { UsagePage } from "./pages/Usage";
import { Brand } from "./ui/brand";
import { IconButton, Tip } from "./ui/controls";
import { FeedbackProvider } from "./ui/feedback";
import { Loading } from "./ui/layout";

const KEY_PAGE = "pd_admin_page";

type Phase =
  | { name: "booting" }
  | { name: "signed_out"; message: LoginMessage | null }
  | { name: "signed_in"; roles: StaffRole[] };

export interface Go {
  page(key: PageKey): void;
  post(postId: string): void;
  member(authorToken: string): void;
}

export function App() {
  const { theme, toggle } = useTheme();
  const [config, setConfig] = useState<PanelConfig | null>(null);
  const [phase, setPhase] = useState<Phase>({ name: "booting" });

  useEffect(() => {
    let cancelled = false;
    const signedOut = (message: LoginMessage | null) => {
      if (!cancelled) setPhase({ name: "signed_out", message });
    };
    onSessionEnded(() => signedOut({ text: "The session ended. Sign in again.", isError: false }));
    (async () => {
      let loaded: PanelConfig;
      try {
        loaded = await loadConfig();
      } catch (error) {
        signedOut({ text: "The panel could not load its settings: " + errorText(error), isError: true });
        return;
      }
      if (cancelled) return;
      setConfig(loaded);
      if (!loaded.available) {
        signedOut({
          text: "The panel is not set up: ADMIN_PANEL_YANDEX_CLIENT_ID is empty in the server config.",
          isError: true,
        });
        return;
      }
      try {
        const result = await finishSignIn();
        if (result === "bad_state") {
          signedOut({ text: "Sign-in was refused: the reply did not match this tab. Try again.", isError: true });
          return;
        }
        if (result === "no_account") {
          signedOut({
            text: "This Yandex ID has no PlantDiseases account yet. Sign in once in the app first.",
            isError: true,
          });
          return;
        }
      } catch (error) {
        signedOut({ text: "Refused: " + errorText(error), isError: true });
        return;
      }
      if (!getSession()) {
        // A new tab or a reopened browser: the session cookie signs it in.
        try {
          if (!(await restoreSession())) {
            signedOut(null);
            return;
          }
        } catch (error) {
          signedOut({
            text: "The saved sign-in could not be checked: " + errorText(error) + ". Reload the page to try again.",
            isError: true,
          });
          return;
        }
        if (cancelled) return;
      }
      try {
        const reply = await moderation.me();
        if (cancelled) return;
        const roles = reply.roles ?? [];
        if (!roles.length) {
          setPhase({ name: "signed_out", message: { text: "This account has no staff role.", isError: true, canSignOut: true } });
          return;
        }
        setPhase({ name: "signed_in", roles });
      } catch (error) {
        if (error instanceof RequestError && error.status === 401) {
          clearSession();
          signedOut({ text: "The session ended. Sign in again.", isError: false });
        } else {
          signedOut({ text: "Refused: " + errorText(error), isError: true, canSignOut: true });
        }
      }
    })();
    return () => {
      cancelled = true;
    };
  }, []);

  const signOut = useCallback(async () => {
    await logout();
    setPhase({ name: "signed_out", message: { text: "Signed out.", isError: false } });
  }, []);

  const themeButton = (
    <IconButton
      icon={theme === "dark" ? Sun : Moon}
      label={theme === "dark" ? "Switch to light theme" : "Switch to dark theme"}
      side="bottom"
      onClick={toggle}
    />
  );

  if (phase.name === "booting") {
    return (
      <div className="boot">
        <Loading />
      </div>
    );
  }
  if (phase.name === "signed_out") {
    return (
      <LoginPage
        canSignIn={Boolean(config?.available)}
        message={phase.message}
        themeButton={themeButton}
        onSignIn={() => config && startSignIn(config)}
        onSignOut={signOut}
      />
    );
  }
  return (
    <FeedbackProvider>
      <Shell roles={phase.roles} themeButton={themeButton} onSignOut={signOut} />
    </FeedbackProvider>
  );
}

function Shell({ roles, themeButton, onSignOut }: { roles: StaffRole[]; themeButton: React.ReactNode; onSignOut: () => void }) {
  const access: Access = useMemo(() => accessOf(roles), [roles]);
  const pages = useMemo(() => allowedPages(access), [access]);
  const [page, setPage] = useState<PageKey>(() => {
    const saved = tabStorage.get(KEY_PAGE) as PageKey | null;
    return saved && pages.includes(saved) ? saved : (pages[0] ?? "queues");
  });
  const [queueKind, setQueueKind] = useState<QueueKind>(access.queues[0] ?? "label_review");
  const [postId, setPostId] = useState<string | null>(null);
  const [memberToken, setMemberToken] = useState("");

  const go: Go = useMemo(
    () => ({
      page(key) {
        if (!pages.includes(key)) return;
        setPostId(null);
        setPage(key);
        tabStorage.set(KEY_PAGE, key);
        window.scrollTo(0, 0);
      },
      post(id) {
        setPostId(id);
        setPage("queues");
        window.scrollTo(0, 0);
      },
      member(token) {
        if (!access.moderator) return;
        setPostId(null);
        setMemberToken(token);
        setPage("member");
        window.scrollTo(0, 0);
      },
    }),
    [pages, access.moderator],
  );

  const nickname = getSession()?.nickname ?? "";

  let content: React.ReactNode;
  switch (page) {
    case "overview":
      content = <OverviewPage go={go} />;
      break;
    case "usage":
      content = <UsagePage />;
      break;
    case "scans":
      content = <ScansPage />;
      break;
    case "diseases":
      content = <DiseasesPage />;
      break;
    case "geo":
      content = <GeoPage />;
      break;
    case "community":
      content = <CommunityPage />;
      break;
    case "status":
      content = <StatusPage />;
      break;
    case "errors":
      content = <ErrorsPage />;
      break;
    case "limits":
      content = <LimitsPage />;
      break;
    case "training":
      content = <TrainingPage />;
      break;
    case "subscriptions":
      content = <SubscriptionsPage />;
      break;
    case "queues":
      content = postId ? (
        <PostReviewPage postId={postId} access={access} go={go} onBack={() => setPostId(null)} />
      ) : (
        <QueuesPage access={access} kind={queueKind} onKind={setQueueKind} go={go} />
      );
      break;
    case "sharedScans":
      content = <SharedScansPage />;
      break;
    case "member":
      content = <MemberPage access={access} token={memberToken} onToken={setMemberToken} />;
      break;
    case "audit":
      content = <AuditPage access={access} go={go} />;
      break;
    case "roles":
      content = <RolesPage go={go} />;
      break;
  }

  return (
    <div className="shell">
      <header className="topbar">
        <Brand />
        <span className="spacer" />
        <div className="who">
          <span className="who-name">{nickname}</span>
          <span className="who-roles">{rolesLabel(roles)}</span>
        </div>
        {themeButton}
        <IconButton icon={LogOut} label="Sign out" side="bottom" onClick={onSignOut} />
      </header>
      <nav className="sidebar" aria-label="Sections">
        <div className="sidebar-inner">
        {NAV.map((group) => {
          const items = group.items.filter((item) => item.allowed(access));
          if (!items.length) return null;
          return (
            <div key={group.label} className="nav-group">
              <div className="nav-group-label">{group.label}</div>
              {items.map(({ key, label, icon: Icon }) => (
                <Tip key={key} label={label} side="right">
                  <button
                    type="button"
                    className={key === page ? "nav-item active" : "nav-item"}
                    aria-current={key === page ? "page" : undefined}
                    aria-label={label}
                    onClick={() => go.page(key)}
                  >
                    <Icon size={18} aria-hidden="true" />
                    <span className="nav-item-label">{label}</span>
                  </button>
                </Tip>
              ))}
            </div>
          );
        })}
        </div>
      </nav>
      <main className="main">{content}</main>
    </div>
  );
}
