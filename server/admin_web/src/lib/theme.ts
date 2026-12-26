// Light or dark. With no saved choice the page follows the system setting
// (the CSS does that on its own); a choice is kept in localStorage.
import { useCallback, useEffect, useState } from "react";

export type Theme = "light" | "dark";
const KEY = "pd_admin_theme";

function saved(): Theme | null {
  try {
    const value = localStorage.getItem(KEY);
    return value === "light" || value === "dark" ? value : null;
  } catch {
    return null;
  }
}

function system(): Theme {
  return window.matchMedia("(prefers-color-scheme: dark)").matches ? "dark" : "light";
}

export function applySavedTheme(): void {
  const choice = saved();
  if (choice) document.documentElement.dataset.theme = choice;
}

export function useTheme(): { theme: Theme; toggle: () => void } {
  const [theme, setTheme] = useState<Theme>(() => saved() ?? system());

  useEffect(() => {
    const media = window.matchMedia("(prefers-color-scheme: dark)");
    const follow = () => {
      if (!saved()) setTheme(system());
    };
    media.addEventListener("change", follow);
    return () => media.removeEventListener("change", follow);
  }, []);

  const toggle = useCallback(() => {
    setTheme((current) => {
      const next: Theme = current === "dark" ? "light" : "dark";
      document.documentElement.dataset.theme = next;
      try {
        localStorage.setItem(KEY, next);
      } catch {
        /* storage blocked: the choice lasts until reload */
      }
      return next;
    });
  }, []);

  return { theme, toggle };
}
