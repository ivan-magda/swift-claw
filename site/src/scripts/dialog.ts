// Shared modal behaviour: scroll lock, backdrop and close-button dismissal, focus return.

const openers = new WeakMap<HTMLDialogElement, HTMLElement | null>();
const wired = new WeakSet<HTMLDialogElement>();

function wire(dialog: HTMLDialogElement) {
  if (wired.has(dialog)) return;
  wired.add(dialog);
  // Close on a click on the backdrop: pressed and released outside the dialog box. A drag that
  // starts inside (selecting text, scrubbing the video) and ends outside also sends a click to
  // the dialog, so the press position matters too.
  const outside = (event: MouseEvent) => {
    const box = dialog.getBoundingClientRect();
    return (
      event.clientX < box.left ||
      event.clientX > box.right ||
      event.clientY < box.top ||
      event.clientY > box.bottom
    );
  };
  let pressedOutside = false;
  dialog.addEventListener("pointerdown", (event) => {
    pressedOutside = event.target === dialog && outside(event);
  });
  dialog.addEventListener("click", (event) => {
    if (pressedOutside && event.target === dialog && outside(event)) dialog.close();
    pressedOutside = false;
  });
  dialog.querySelectorAll<HTMLButtonElement>("[data-close]").forEach((button) => {
    button.addEventListener("click", () => dialog.close());
  });
  dialog.addEventListener("close", () => {
    if (!document.querySelector("dialog[open]")) {
      document.documentElement.style.removeProperty("overflow");
    }
    openers.get(dialog)?.focus({ preventScroll: true });
  });
}

export function openDialog(dialog: HTMLDialogElement, opener: HTMLElement | null): void {
  wire(dialog);
  openers.set(dialog, opener);
  document.documentElement.style.overflow = "hidden";
  if (!dialog.open) dialog.showModal();
}
