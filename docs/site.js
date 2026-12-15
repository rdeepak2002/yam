const page = document.documentElement;
const reduced = matchMedia("(prefers-reduced-motion: reduce)");
const modes = document.querySelectorAll("[data-mode]");
const zoom = document.querySelector("#zoom");
const player = document.querySelector("#film");
const watch = document.querySelector("#watch");
// Use the initial poster's cache key for both themes and their videos.
const filmVersion = new URL(player.poster, document.baseURI).search;
let mode = "light";
let pending;
let enlarged;
try {
  const saved = localStorage.getItem("yam-mode");
  if (saved === "dark") mode = saved;
} catch {}

// Keep one player and a single audio stream. A second theme change while
// metadata loads should continue from the original position.
function changeFilm(theme) {
  const suffix = theme === "dark" ? "-dark" : "";
  const url = `gallery/yam${suffix}.mp4${filmVersion}`;
  if (player.getAttribute("src") === url) return;
  const state = pending ?? {
    time: player.ended ? 0 : player.currentTime,
    playing: !player.paused && !player.ended,
    rate: player.playbackRate,
    captions: player.textTracks[0]?.mode
  };
  pending = state;
  player.poster = `gallery/film-still${suffix}.png${filmVersion}`;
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
  const theme = mode;
  page.dataset.color = theme;
  const symbol = theme === "dark" ? "yam-dark.svg" : "yam.svg";
  document.querySelectorAll(".brand img").forEach(img => img.src = symbol);
  document.querySelector('link[rel="icon"]').href = symbol;
  document.querySelector('meta[name="theme-color"]').content = theme === "dark" ? "#111033" : "#ffede0";
  modes.forEach(button => button.setAttribute("aria-pressed", button.dataset.mode === mode));
  for (const img of document.querySelectorAll("[data-shot]")) {
    const version = new URL(img.src, document.baseURI).search;
    img.src = "gallery/" + img.dataset.shot + "-" + theme + ".png" + version;
  }
  if (zoom.open) zoom.querySelector("img").src = enlarged.src;
  changeFilm(theme);
}
for (const button of modes) {
  button.onclick = () => {
    mode = button.dataset.mode;
    try { localStorage.setItem("yam-mode", mode); } catch {}
    display();
  };
}

for (const button of document.querySelectorAll(".expand")) {
  button.onclick = () => {
    enlarged = button.querySelector("img");
    const img = zoom.querySelector("img");
    img.src = enlarged.src;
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
// Let the native controls handle arrow keys. J and L work while focused.
player.addEventListener("keydown", event => {
  if (event.metaKey || event.altKey || event.ctrlKey || !Number.isFinite(player.duration)) return;
  const delta = { j: -10, l: 10 }[event.key.toLowerCase()];
  if (!delta) return;
  event.preventDefault();
  player.currentTime = Math.max(0, Math.min(player.duration, player.currentTime + delta));
});
player.addEventListener("seeking", () => { watch.hidden = true; });
watch.hidden = false;
watch.onclick = () => jump(0);
player.addEventListener("play", () => { watch.hidden = true; });
player.addEventListener("ended", () => { watch.hidden = false; });
display();
