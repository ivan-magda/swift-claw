export const reducedMotion = matchMedia("(prefers-reduced-motion: reduce)");

type UmamiData = Record<string, string | number>;

declare global {
  interface Window {
    umami?: { track: (event: string, data?: UmamiData) => void };
  }
}

/** Sends an Umami event when analytics is configured; a no-op otherwise. */
export function track(event: string, data?: UmamiData): void {
  window.umami?.track(event, data);
}
