// Demo films and posters live in src/assets/demos/ and are produced by the private promo tool
// (swift-claw-promo/promo/tools/site-assets.sh), which also writes manifest.json from ffprobe.
// Importing them through Vite gives hashed /_astro/ URLs that can be cached as immutable.
import { demos } from "./site";

interface ManifestFile {
  file: string;
  bytes: number;
  codec?: string;
}

interface ManifestEntry {
  frames: number;
  fps: number;
  duration: number;
  av1: ManifestFile & { codec: string };
  h264: ManifestFile & { codec: string };
  poster: ManifestFile;
}

export interface DemoMedia {
  av1: { url: string; type: string; bitrate: number };
  h264: { url: string; type: string };
  poster: string;
  /** Rounded seconds, e.g. "12 s". */
  duration: string;
  seconds: number;
}

const urls = import.meta.glob<string>("../assets/demos/*.{mp4,webp}", {
  eager: true,
  query: "?url",
  import: "default",
});
const manifests = import.meta.glob<Record<string, ManifestEntry>>("../assets/demos/manifest.json", {
  eager: true,
  import: "default",
});
const manifest = Object.values(manifests)[0] ?? {};

function urlFor(file: string): string | undefined {
  return urls[`../assets/demos/${file}`];
}

function formatSeconds(seconds: number): string {
  const rounded = Math.round(seconds * 2) / 2;
  return `${Number.isInteger(rounded) ? rounded : rounded.toFixed(1)} s`;
}

function load(id: string): DemoMedia | null {
  const entry = manifest[id];
  if (!entry) return null;
  const av1 = urlFor(entry.av1.file);
  const h264 = urlFor(entry.h264.file);
  const poster = urlFor(entry.poster.file);
  if (!av1 || !h264 || !poster) return null;
  return {
    av1: {
      url: av1,
      type: `video/mp4; codecs="${entry.av1.codec}"`,
      bitrate: Math.round((entry.av1.bytes * 8) / entry.duration),
    },
    h264: { url: h264, type: `video/mp4; codecs="${entry.h264.codec}"` },
    poster,
    duration: formatSeconds(entry.duration),
    seconds: entry.duration,
  };
}

const media = new Map(demos.map((demo) => [demo.id, load(demo.id)]));

// The production build must not ship a demo without its films and poster.
const missing = [...media].filter(([, m]) => !m).map(([id]) => id);
if (missing.length && import.meta.env.PROD) {
  throw new Error(`Demo media missing for: ${missing.join(", ")} (see src/assets/demos/)`);
}

export function demoMedia(id: string): DemoMedia | null {
  return media.get(id) ?? null;
}
