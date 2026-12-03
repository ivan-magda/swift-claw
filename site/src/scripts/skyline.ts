// The seeded pixel skyline behind "Bring it home." Drawn at one third of CSS resolution and
// scaled up with image-rendering: pixelated. It is below the fold, so it waits for idle time.

export function initSkyline(): void {
  const skyline = document.querySelector<HTMLElement>(".skyline");
  if (!skyline) return;
  const canvas = document.createElement("canvas");
  skyline.append(canvas);

  function paint() {
    const w = (canvas.width = Math.max(1, Math.round(skyline!.clientWidth / 3)));
    const h = (canvas.height = Math.max(1, Math.round(skyline!.clientHeight / 3)));
    const city = canvas.getContext("2d");
    if (!city) return;
    let seed = 12021;
    const random = () => {
      seed = (seed * 1664525 + 1013904223) >>> 0;
      return seed / 4294967296;
    };
    city.clearRect(0, 0, w, h);
    for (let i = 0; i < Math.floor(w / 4); i++) {
      city.fillStyle = random() > 0.85 ? "#e5c4ba" : "#655573";
      city.fillRect(Math.floor(random() * w), Math.floor(random() * h * 0.56), 1, 1);
    }
    for (let layer = 0; layer < 3; layer++) {
      const shade = ["#4c3b60", "#30263f", "#161322"][layer]!;
      for (let x = -5; x < w; ) {
        const width = Math.floor(7 + random() * (9 + layer * 3));
        const top = Math.floor(h * (0.32 + layer * 0.14 + random() * 0.3));
        city.fillStyle = shade;
        city.fillRect(x, top, width, h - top);
        if (random() > 0.66) city.fillRect(x + 3, top - 3, Math.max(2, width - 6), 3);
        if (random() > 0.72) {
          city.fillRect(x + 5, top - 10, 1, 10);
          city.fillStyle = "#c18983";
          city.fillRect(x + 5, top - 10, 1, 1);
        }
        for (let y = top + 4; y < h; y += 6) {
          for (let j = x + 2; j < x + width - 2; j += 4) {
            if (random() > 0.7) {
              city.fillStyle = random() > 0.6 ? "#bc7f70" : "#716078";
              city.fillRect(j, y, 1, 2);
            }
          }
        }
        x += width + Math.floor(random() * 3);
      }
    }
  }

  const start = () => new ResizeObserver(paint).observe(skyline);
  // Safari before 18.4 has no requestIdleCallback.
  if (typeof window.requestIdleCallback === "function") {
    window.requestIdleCallback(start, { timeout: 1500 });
  } else {
    setTimeout(start, 200);
  }
}
