// Progressive enhancement for the landing page. The HTML works without any of this.
import { initCopy } from "./copy";
import { initDial } from "./dial";
import { initPlayer } from "./player";
import { initRain } from "./rain";
import { initSkyline } from "./skyline";

initDial();
initRain();
initPlayer();
initCopy();
initSkyline();

const monitor = document.querySelector(".crt-link");
if (monitor) {
  new IntersectionObserver(([entry]) => {
    monitor.classList.toggle("in-view", Boolean(entry?.isIntersecting));
  }).observe(monitor);
}
