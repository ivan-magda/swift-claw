// The film library dialog. Links to the H.264 files work without JS; here they open the modal
// player instead. The <video> gets its sources only when a film is chosen, so the page loads
// no video bytes before a click.
import { openDialog } from "./dialog";
import { reducedMotion, track } from "./motion";

type Codec = "av1" | "h264";

let codecChoice: Promise<Codec> | null = null;

// AV1 only where the device decodes it efficiently (hardware or a cheap software path);
// otherwise H.264. Safari answers "unsupported" for AV1 without a hardware decoder.
function chooseCodec(item: HTMLElement): Promise<Codec> {
  if (codecChoice) return codecChoice;
  const type = item.dataset.av1Type;
  const bitrate = Number(item.dataset.av1Bitrate) || 1_500_000;
  if (!type || !navigator.mediaCapabilities?.decodingInfo) {
    codecChoice = Promise.resolve("h264");
    return codecChoice;
  }
  codecChoice = navigator.mediaCapabilities
    .decodingInfo({
      type: "file",
      video: { contentType: type, width: 1080, height: 1080, bitrate, framerate: 60 },
    })
    .then((info): Codec => (info.supported && info.powerEfficient ? "av1" : "h264"))
    .catch((): Codec => "h264");
  return codecChoice;
}

export function initPlayer(): void {
  const dialog = document.querySelector<HTMLDialogElement>("#films");
  if (!dialog) return;
  const video = dialog.querySelector("video")!;
  const title = dialog.querySelector<HTMLElement>("#player-title")!;
  const what = dialog.querySelector<HTMLElement>("#player-what")!;
  const note = dialog.querySelector<HTMLElement>(".player-text .note")!;
  const items = [...dialog.querySelectorAll<HTMLAnchorElement>(".choice")];

  let current: HTMLAnchorElement | null = null;
  let from = "library";
  let request = 0;

  function clear() {
    video.pause();
    video.replaceChildren();
    video.removeAttribute("src");
    video.removeAttribute("poster");
    video.load();
  }

  async function pick(item: HTMLAnchorElement, autoplay: boolean) {
    const ticket = ++request;
    current = item;
    items.forEach((other) => other.setAttribute("aria-current", String(other === item)));

    const caption = item.parentElement?.querySelector(".choice-caption");
    title.textContent = item.querySelector(".cname")?.textContent ?? "";
    const description = caption?.querySelector(".what");
    what.replaceChildren(...(description ? description.cloneNode(true).childNodes : []));
    const noteText = caption?.querySelector(".note")?.textContent ?? "";
    note.textContent = noteText;
    note.hidden = !noteText;
    video.setAttribute("aria-label", `${title.textContent}, silent demo film`);

    clear();
    if (item.dataset.poster) video.poster = item.dataset.poster;
    const codec = await chooseCodec(item);
    if (ticket !== request) return;
    const source = document.createElement("source");
    if (codec === "av1" && item.dataset.av1) {
      source.src = item.dataset.av1;
      source.type = item.dataset.av1Type ?? "video/mp4";
    } else {
      source.src = item.href;
      source.type = item.dataset.h264Type ?? "video/mp4";
    }
    video.append(source);
    video.load();
    if (autoplay && !reducedMotion.matches) video.play().catch(() => {});
  }

  video.addEventListener("playing", () => {
    if (!current || current.dataset.tracked) return;
    current.dataset.tracked = "1";
    track("demo-play", { id: current.dataset.demo ?? "", from });
  });

  // Cmd/Ctrl/Shift/Alt-click keeps the link's own behaviour: the H.264 file in a new tab.
  const modified = (event: MouseEvent) =>
    event.metaKey || event.ctrlKey || event.shiftKey || event.altKey || event.button !== 0;

  items.forEach((item) => {
    item.addEventListener("click", (event) => {
      if (modified(event)) return;
      event.preventDefault();
      from = "library";
      void pick(item, true);
      if (window.innerWidth < 700) dialog.scrollTo({ top: 0, behavior: "instant" });
    });
  });

  function open(trigger: HTMLElement, id: string | undefined, source: string) {
    const item = items.find((candidate) => candidate.dataset.demo === id) ?? items[0];
    if (!item) return;
    from = source;
    openDialog(dialog!, trigger);
    void pick(item, Boolean(id));
    const list = dialog!.querySelector<HTMLElement>(".chapters");
    if (id && list && list.scrollHeight > list.clientHeight && window.innerWidth >= 700) {
      list.scrollTop = Math.max(0, item.offsetTop - list.offsetTop - list.clientHeight / 2);
    }
  }

  document.querySelectorAll<HTMLElement>("[data-demo]:not(.choice)").forEach((trigger) => {
    trigger.addEventListener("click", (event) => {
      if (modified(event)) return;
      event.preventDefault();
      open(trigger, trigger.dataset.demo, trigger.dataset.from ?? "page");
    });
  });
  document.querySelectorAll<HTMLElement>("[data-library]").forEach((trigger) => {
    trigger.addEventListener("click", (event) => {
      event.preventDefault();
      open(trigger, undefined, "library");
    });
  });

  dialog.addEventListener("close", () => {
    request++;
    current = null;
    items.forEach((item) => item.setAttribute("aria-current", "false"));
    clear();
  });
  document.addEventListener("visibilitychange", () => {
    if (document.hidden) video.pause();
  });
  // On phones the dialog scrolls as a whole; pause when the film scrolls out of view.
  new IntersectionObserver(([entry]) => {
    if (entry && !entry.isIntersecting && dialog.open) video.pause();
  }).observe(video);
}
