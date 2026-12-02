// The statusline's local time, updated on each minute boundary.
export function initClock(): void {
  const wrap = document.querySelector<HTMLElement>(".localtime");
  const time = document.querySelector<HTMLTimeElement>("#localtime");
  if (!wrap || !time) return;

  const show = () => {
    const now = new Date();
    const text = now.toLocaleTimeString([], { hour: "2-digit", minute: "2-digit", hour12: false });
    time.textContent = text;
    time.dateTime = text;
    return now;
  };

  const schedule = () => {
    const now = show();
    const untilNextMinute = 60_000 - (now.getSeconds() * 1000 + now.getMilliseconds());
    window.setTimeout(schedule, untilNextMinute + 50);
  };

  schedule();
  wrap.hidden = false;
}
