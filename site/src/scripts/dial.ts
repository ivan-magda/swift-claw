// The night shift dial. Time only runs forward: stepping on through the night
// (19:10 → 23:40 → 07:00 → 19:10) turns both hands clockwise, stepping back turns them
// counter-clockwise. The hour hand travels the real elapsed time; the minute hand travels
// the elapsed time modulo one turn, so a long jump never spins it for seconds.
import { reducedMotion } from "./motion";

const NIGHT = 24 * 60;
const START_HOUR_ANGLE = 215; // 19:10
const START_MINUTE_ANGLE = 60;

export function initDial(): void {
  const clock = document.querySelector<HTMLElement>(".clock");
  const story = document.querySelector<HTMLElement>(".story");
  const statusNode = document.querySelector<HTMLElement>("#moment-status");
  if (!clock || !story || !statusNode) return;
  const status = statusNode;
  // Show one moment at a time only once the dial works; until then all three stay readable.
  story.classList.add("dial-ready");

  const hour = clock.querySelector<HTMLElement>(".hour")!;
  const minute = clock.querySelector<HTMLElement>(".minute")!;
  const surface = clock.querySelector<HTMLElement>(".advance")!;
  const moments = [...story.querySelectorAll<HTMLElement>(".moment")];
  const radios = [...document.querySelectorAll<HTMLButtonElement>("[data-moment]")];
  const minutesOf = (index: number) => Number(moments[index]!.dataset.minutes);

  let active = 0;
  let hourAngle = START_HOUR_ANGLE;
  let minuteAngle = START_MINUTE_ANGLE;

  function turnHands(from: number, to: number, direction: 1 | -1) {
    const elapsed =
      direction === 1
        ? (minutesOf(to) - minutesOf(from) + NIGHT) % NIGHT
        : -((minutesOf(from) - minutesOf(to) + NIGHT) % NIGHT);
    hourAngle += elapsed * 0.5;
    minuteAngle += Math.sign(elapsed) * ((Math.abs(elapsed) * 6) % 360);
    hour.style.setProperty("--angle", `${hourAngle}deg`);
    minute.style.setProperty("--angle", `${minuteAngle}deg`);
  }

  function select(index: number, direction: 1 | -1, focus = false) {
    index = (index + moments.length) % moments.length;
    if (index === active) return;
    turnHands(active, index, direction);
    active = index;

    moments.forEach((moment, i) => moment.toggleAttribute("data-active", i === index));
    radios.forEach((radio, i) => {
      const on = i === index;
      radio.setAttribute("aria-checked", String(on));
      radio.tabIndex = on ? 0 : -1;
    });
    if (focus) radios[index]?.focus();

    const moment = moments[index]!;
    const time = moment.querySelector(".moment-time")?.textContent ?? "";
    const label = moment.querySelector(".moment-label")?.textContent ?? "";
    const title = moment.querySelector(".moment-title")?.textContent?.trim() ?? "";
    status.textContent = `${time}, ${label}: ${title}`;

    if (!reducedMotion.matches) {
      moment.animate(
        [
          { opacity: 0.45, transform: "translateX(5px)" },
          { opacity: 1, transform: "translateX(0)" },
        ],
        { duration: 240, easing: "ease-out" },
      );
    }
  }

  radios.forEach((radio, i) => {
    radio.addEventListener("click", () => select(i, i > active ? 1 : -1));
    radio.addEventListener("keydown", (event) => {
      const step =
        event.key === "ArrowRight" || event.key === "ArrowDown"
          ? 1
          : event.key === "ArrowLeft" || event.key === "ArrowUp"
            ? -1
            : 0;
      if (event.key === "Home" || event.key === "End") {
        event.preventDefault();
        const target = event.key === "Home" ? 0 : moments.length - 1;
        select(target, target > active ? 1 : -1, true);
        return;
      }
      if (!step) return;
      event.preventDefault();
      select(active + step, step, true);
    });
  });

  // Pointer surface: a tap steps forward, a horizontal drag steps in its direction.
  let drag: { x: number; y: number } | null = null;
  surface.addEventListener("pointerdown", (event) => {
    drag = { x: event.clientX, y: event.clientY };
    surface.setPointerCapture(event.pointerId);
  });
  surface.addEventListener("pointerup", (event) => {
    if (!drag) return;
    const dx = event.clientX - drag.x;
    const dy = event.clientY - drag.y;
    drag = null;
    if (Math.abs(dx) > 18 && Math.abs(dx) >= Math.abs(dy)) {
      const direction = dx > 0 ? 1 : -1;
      select(active + direction, direction);
    } else if (Math.hypot(dx, dy) < 10) {
      select(active + 1, 1);
    }
  });
  surface.addEventListener("pointercancel", () => {
    drag = null;
  });
}
