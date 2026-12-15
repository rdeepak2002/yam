const page = document.documentElement;
const system = matchMedia("(prefers-color-scheme: dark)");
const reduced = matchMedia("(prefers-reduced-motion: reduce)");
const modes = document.querySelectorAll("[data-mode]");
const zoom = document.querySelector("#zoom");
const player = document.querySelector("#film");
const watch = document.querySelector("#watch");
const download = document.querySelector("#download-film");
let mode = "auto";
let pending;
let enlarged;
try {
  const saved = localStorage.getItem("yam-mode");
  if (["light", "auto", "dark"].includes(saved)) mode = saved;
} catch {}

// Keep one player and a single audio stream. A second theme change while
// metadata loads should continue from the original position.
function changeFilm(theme) {
  const url = theme === "dark" ? "gallery/yam-dark.mp4" : "gallery/yam.mp4";
  if (player.getAttribute("src") === url) return;
  const state = pending ?? {
    time: player.ended ? 0 : player.currentTime,
    playing: !player.paused && !player.ended,
    rate: player.playbackRate,
    captions: player.textTracks[0]?.mode
  };
  pending = state;
  player.poster = theme === "dark" ? "gallery/film-still-dark.png" : "gallery/film-still.png";
  download.href = url;
  player.onloadedmetadata = () => {
    player.onloadedmetadata = null;
    pending = null;
    if (state.time) player.currentTime = Math.min(state.time, player.duration);
    player.playbackRate = state.rate;
    if (state.captions && player.textTracks[0]) player.textTracks[0].mode = state.captions;
    watch.hidden = state.time > 0 || state.playing;
  };
  player.src = url;
  if (state.playing) play();
}

function display() {
  const theme = mode === "auto" ? (system.matches ? "dark" : "light") : mode;
  page.dataset.color = theme;
  document.querySelector('meta[name="theme-color"]').content = theme === "dark" ? "#111033" : "#ffede0";
  modes.forEach(button => button.setAttribute("aria-pressed", button.dataset.mode === mode));
  for (const img of document.querySelectorAll("[data-shot]")) {
    img.src = "gallery/" + img.dataset.shot + "-" + theme + ".webp";
  }
  if (zoom.open) zoom.querySelector("img").src = previewImage();
  changeFilm(theme);
}
for (const button of modes) {
  button.onclick = () => {
    mode = button.dataset.mode;
    try { localStorage.setItem("yam-mode", mode); } catch {}
    display();
  };
}
system.addEventListener("change", display);

function previewImage() {
  if (enlarged.dataset.layout) return "gallery/" + enlarged.dataset.layout + "-" + page.dataset.color + ".png";
  return enlarged.src;
}
for (const button of document.querySelectorAll(".expand, [data-layout]")) {
  button.onclick = () => {
    enlarged = button.querySelector("img") ?? button;
    const img = zoom.querySelector("img");
    img.src = previewImage();
    img.alt = enlarged.alt ?? button.getAttribute("aria-label");
    zoom.showModal();
  };
}
zoom.onclick = event => {
  if (event.target === zoom) zoom.close();
};
function play() {
  const start = player.play();
  start.catch(error => {
    if (error.name !== "AbortError") watch.hidden = false;
  });
}
function jump(seconds) {
  if (pending) {
    pending.time = seconds;
    pending.playing = true;
  } else {
    player.currentTime = seconds;
  }
  player.focus({ preventScroll: true });
  player.scrollIntoView({ block: "center", behavior: reduced.matches ? "instant" : "smooth" });
  play();
}
document.querySelector("#watch-demo").onclick = event => {
  event.preventDefault();
  jump(0);
};
for (const chapter of document.querySelectorAll("[data-at]")) {
  chapter.onclick = () => jump(Number(chapter.dataset.at));
}
watch.hidden = false;
watch.onclick = () => jump(0);
player.addEventListener("play", () => { watch.hidden = true; });
player.addEventListener("ended", () => { watch.hidden = false; });
display();
