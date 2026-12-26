/** The bridge that ShellWeb puts in every page it shows. */
export type Theme = { dark: boolean; accent: string; contrast: boolean; reduceMotion: boolean };

export type Shell = {
  theme: Theme;
  /** Asks the app. Rejects when the app has no answer or its handler fails. */
  send<Reply = unknown>(name: string, value?: unknown): Promise<Reply>;
  /** Listens to the app. Returns a function that stops listening. */
  on<Value = unknown>(name: string, listener: (value: Value) => void): () => void;
};

declare global {
  interface Window {
    shell: Shell;
  }
}

export const shell = (): Shell => window.shell;

/** Black or white, whichever reads better on this color (`#rrggbb`). */
export function textOn(color: string): string {
  const [red, green, blue] = [1, 3, 5].map((at) => {
    const part = parseInt(color.slice(at, at + 2), 16) / 255;
    return part <= 0.04045 ? part / 12.92 : ((part + 0.055) / 1.055) ** 2.4;
  }) as [number, number, number];
  const light = 0.2126 * red + 0.7152 * green + 0.0722 * blue;
  // White down to 3:1, as macOS does on its own accent colors, black below that.
  return 1.05 / (light + 0.05) >= 3 ? '#ffffff' : '#000000';
}

/** Keeps the colors in theme.css in step with the app. Call it once, before the first drawing. */
export function followTheme(changed?: (theme: Theme) => void) {
  const apply = (theme: Theme) => {
    const page = document.documentElement;
    page.dataset.theme = theme.dark ? 'dark' : 'light';
    page.toggleAttribute('data-contrast', theme.contrast);
    page.toggleAttribute('data-reduce-motion', theme.reduceMotion);
    if (/^#[0-9a-f]{6}$/i.test(theme.accent ?? '')) page.style.setProperty('--on-accent', textOn(theme.accent));
    changed?.(theme);
  };
  if (shell().theme) apply(shell().theme);
  return shell().on<Theme>('theme', apply);
}
