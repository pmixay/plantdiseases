import { Sprout } from "lucide-react";

export function Brand({ large }: { large?: boolean }) {
  return (
    <span className={large ? "brand brand-large" : "brand"}>
      <span className="brand-mark">
        <Sprout size={large ? 30 : 20} aria-hidden="true" />
      </span>
      <span className="brand-name">PD panel</span>
    </span>
  );
}

/** The Yandex mark: a red disc with the white letter, drawn here, not fetched. */
function YandexMark() {
  return (
    <svg className="ya-mark" viewBox="0 0 44 44" width="28" height="28" aria-hidden="true" focusable="false">
      <circle cx="22" cy="22" r="22" fill="#fc3f1d" />
      <path
        fill="#ffffff"
        d="M25.2438 12.3208H23.0173C19.2005 12.3208 17.2921 14.2292 17.2921 17.0919C17.2921 20.2727 18.5644 21.863 21.427 23.7714L23.6535 25.3618L17.2921 35.2221H12.2029L18.2463 26.3161C14.7475 23.7714 12.839 21.5449 12.839 17.4099C12.839 12.3208 16.3379 8.82202 23.0173 8.82202H29.6968V35.2221H25.2438V12.3208Z"
      />
    </svg>
  );
}

export function YandexButton({ disabled, onClick }: { disabled: boolean; onClick: () => void }) {
  return (
    <button type="button" className="ya-btn" disabled={disabled} onClick={onClick}>
      <YandexMark />
      <span>Sign in with Yandex ID</span>
    </button>
  );
}
