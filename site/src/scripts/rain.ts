// Window rain over the hero scene. Off by default. Drops are pixel-art streaks on a grid of
// 2 CSS px, drawn at the display's pixel ratio so they stay crisp on Retina screens. Animation
// pauses when the scene is offscreen or the tab is hidden; with reduced motion a single still frame
// is drawn.
import { reducedMotion } from "./motion";

interface Drop {
  x: number;
  y: number;
  speed: number;
  segments: number;
  alpha: number;
}

const PIXEL = 2; // CSS px per rain pixel
const SEGMENT = 4; // rain pixels per straight run; each run steps one pixel left
const DRIFT = 1 / SEGMENT; // horizontal travel per unit of fall, so motion follows the slant

export function initRain(): void {
  const button = document.querySelector<HTMLButtonElement>(".weather");
  const canvas = document.querySelector<HTMLCanvasElement>(".rain");
  const scene = document.querySelector<HTMLElement>("#scene");
  const context = canvas?.getContext("2d");
  if (!button || !canvas || !scene || !context) return;

  let on = false;
  let visible = false;
  let frame = 0;
  let last = 0;
  let width = 0;
  let height = 0;
  let ratio = 1;
  let drops: Drop[] = [];

  // Deterministic layout so the still frame looks the same on every visit.
  function seedDrops() {
    const count = Math.round((width * height) / 4200);
    drops = Array.from({ length: count }, (_, i) => ({
      x: (i * 0.618034) % 1,
      y: (i * 0.38197 + i * i * 0.25133) % 1,
      speed: 300 + (i % 5) * 45,
      segments: 1 + (i % 3 === 0 ? 1 : 0),
      alpha: 0.3 + (i % 3) * 0.12,
    }));
  }

  function resize() {
    ratio = Math.min(window.devicePixelRatio || 1, 2);
    width = canvas!.clientWidth;
    height = canvas!.clientHeight;
    canvas!.width = Math.max(1, Math.round(width * ratio));
    canvas!.height = Math.max(1, Math.round(height * ratio));
    seedDrops();
  }

  function paint(time: number) {
    const unit = Math.max(1, Math.round(PIXEL * ratio));
    const span = height + 40;
    context!.clearRect(0, 0, canvas!.width, canvas!.height);
    context!.fillStyle = "#cbbdf2";
    for (const drop of drops) {
      const fall = (time / 1000) * drop.speed;
      const y = ((drop.y * span + fall) % span) - 20;
      const x = (((drop.x * width - fall * DRIFT) % width) + width) % width;
      // Snap to the rain grid in device pixels, then draw one straight run per segment,
      // stepping left. Snapping after scaling keeps drops spread over the whole canvas when the
      // pixel ratio is fractional (browser zoom, 125% displays).
      const gx = Math.round((x * ratio) / unit) * unit;
      const gy = Math.round((y * ratio) / unit) * unit;
      context!.globalAlpha = drop.alpha;
      for (let s = 0; s < drop.segments; s++) {
        context!.fillRect(gx - s * unit, gy + s * SEGMENT * unit, unit, SEGMENT * unit);
      }
    }
    context!.globalAlpha = 1;
  }

  function loop(time: number) {
    // About 30 frames per second suits the pixel look and halves the work.
    if (time - last >= 32) {
      last = time;
      paint(time);
    }
    frame = requestAnimationFrame(loop);
  }

  function update() {
    cancelAnimationFrame(frame);
    if (!on) {
      context!.clearRect(0, 0, canvas!.width, canvas!.height);
      return;
    }
    if (reducedMotion.matches) {
      paint(0);
      return;
    }
    if (visible && !document.hidden) frame = requestAnimationFrame(loop);
  }

  button.addEventListener("click", () => {
    on = !on;
    button.setAttribute("aria-pressed", String(on));
    update();
  });

  new IntersectionObserver(([entry]) => {
    visible = entry?.isIntersecting ?? false;
    update();
  }).observe(scene);
  new ResizeObserver(() => {
    resize();
    update();
  }).observe(scene);
  reducedMotion.addEventListener("change", update);
  document.addEventListener("visibilitychange", update);
}
