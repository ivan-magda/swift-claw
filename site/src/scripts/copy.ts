// Copy buttons ([data-copy="<element id>"], optionally with data-copy-text). Falls back to execCommand, then to a dialog with
// the text preselected for manual copying.
import { openDialog } from "./dialog";

let toastTimer = 0;

function notify(message: string) {
  const toast = document.querySelector<HTMLElement>(".toast");
  if (!toast) return;
  window.clearTimeout(toastTimer);
  toast.textContent = message;
  toast.classList.add("on");
  toastTimer = window.setTimeout(() => toast.classList.remove("on"), 2600);
}

async function writeClipboard(text: string, trigger: HTMLElement): Promise<boolean> {
  try {
    await navigator.clipboard.writeText(text);
    return true;
  } catch {
    // Older or locked-down browsers: try the legacy path.
  }
  const area = document.createElement("textarea");
  area.value = text;
  area.setAttribute("readonly", "");
  area.style.position = "fixed";
  area.style.opacity = "0";
  document.body.append(area);
  area.select();
  let ok = false;
  try {
    ok = document.execCommand("copy");
  } catch {
    ok = false;
  }
  area.remove();
  trigger.focus({ preventScroll: true });
  return ok;
}

export function initCopy(): void {
  const fallback = document.querySelector<HTMLDialogElement>("#copy-fallback");
  const field = fallback?.querySelector("textarea");

  document.querySelectorAll<HTMLButtonElement>("[data-copy]").forEach((button) => {
    button.addEventListener("click", async () => {
      // data-copy-text holds the exact text (the prompt keeps its Markdown backticks);
      // otherwise copy what the element shows.
      const source = document.getElementById(button.dataset.copy ?? "");
      const text = button.dataset.copyText ?? source?.textContent?.trim();
      if (!text) return;
      if (await writeClipboard(text, button)) {
        notify(button.dataset.copied ?? "Copied.");
        return;
      }
      if (!fallback || !field) return;
      field.value = text;
      openDialog(fallback, button);
      field.focus();
      field.select();
    });
  });
}
