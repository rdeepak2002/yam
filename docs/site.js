const page = document.documentElement;
const system = matchMedia("(prefers-color-scheme: dark)");
const reduced = matchMedia("(prefers-reduced-motion: reduce)");
const modes = document.querySelectorAll("[data-mode]");
const motion = document.querySelector("#motion");
const zoom = document.querySelector("#zoom");
const film = document.querySelector("#film");
const player = film.querySelector("video");
let animate = !reduced.matches;
let mode = "light";
let enlarged;
try {
  const saved = localStorage.getItem("yam-mode");
  if (["light", "auto", "dark"].includes(saved)) mode = saved;
} catch {}

function display() {
  const theme = mode === "auto" ? (system.matches ? "dark" : "light") : mode;
  page.dataset.color = theme;
  modes.forEach((button) => button.setAttribute("aria-pressed", button.dataset.mode === mode));
  for (const img of document.querySelectorAll("img[data-art]")) {
    const name = img.dataset.art;
    const ext = name === "whisker-quest" && animate ? "gif" : "png";
    img.src = "gallery/" + name + "-" + theme + "." + ext;
  }
  motion.textContent = animate ? "Pause animation" : "Play animation";
  if (zoom.open) zoom.querySelector("img").src = enlarged.src;
}
for (const button of modes) {
  button.onclick = () => {
    mode = button.dataset.mode;
    try {
      localStorage.setItem("yam-mode", mode);
    } catch {}
    display();
  };
}
motion.onclick = () => {
  animate = !animate;
  display();
};
system.addEventListener("change", display);
reduced.addEventListener("change", () => {
  animate = !reduced.matches;
  display();
});
for (const button of document.querySelectorAll(".expand")) {
  button.onclick = () => {
    enlarged = button.querySelector("img");
    const img = zoom.querySelector("img");
    img.src = enlarged.src;
    img.alt = enlarged.alt;
    zoom.showModal();
  };
}
document.querySelector("#watch").onclick = (event) => {
  if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
  event.preventDefault();
  film.showModal();
  player.play().catch(() => player.focus());
};
film.onclose = () => player.pause();
for (const dialog of [zoom, film]) {
  dialog.onclick = (event) => {
    if (event.target === dialog) dialog.close();
  };
}
display();
