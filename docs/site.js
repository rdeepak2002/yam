const page = document.documentElement;
const system = matchMedia("(prefers-color-scheme: dark)");
const reduced = matchMedia("(prefers-reduced-motion: reduce)");
const modes = document.querySelectorAll("[data-mode]");
const motion = document.querySelector("#motion");
const zoom = document.querySelector("#zoom");
const player = document.querySelector("#film");
const watch = document.querySelector("#watch");
const still = document.querySelector("#still");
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
    const art = name === "whisker-quest" ? name + (animate ? ".gif" : ".png") : name + "-" + theme + ".png";
    img.src = "gallery/" + art;
  }
  player.poster = "gallery/blender-" + theme + ".png";
  motion.textContent = animate ? "Pause animation" : "Play animation";
  if (zoom.open) zoom.querySelector("img").src = previewImage();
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
function previewImage() {
  if (enlarged?.dataset.layout) return "gallery/" + enlarged.dataset.layout + "-" + page.dataset.color + ".png";
  return enlarged?.src ?? player.poster;
}
function enlarge(source) {
  enlarged = source;
  const img = zoom.querySelector("img");
  img.src = previewImage();
  img.alt =
    source?.alt ?? source?.getAttribute("aria-label") ??
    "A Rust mixer in Ghostty beside its drum machine in Blender, in the Soundstage space";
  zoom.showModal();
}
for (const button of document.querySelectorAll(".expand")) {
  button.onclick = () => enlarge(button.querySelector("img"));
}
for (const button of document.querySelectorAll("[data-layout]")) {
  button.onclick = () => enlarge(button);
}
zoom.onclick = (event) => {
  if (event.target === zoom) zoom.close();
};
still.hidden = false;
still.onclick = () => enlarge();
watch.hidden = false;
watch.onclick = () => {
  player.focus({ preventScroll: true });
  player.play().catch(() => player.focus());
};
player.addEventListener("play", () => {
  watch.hidden = true;
  const frame = player.getBoundingClientRect();
  if (frame.bottom > innerHeight || frame.top < 0) {
    player.scrollIntoView({ block: "center", behavior: reduced.matches ? "instant" : "smooth" });
  }
});
player.addEventListener("ended", () => {
  watch.hidden = false;
});
display();
