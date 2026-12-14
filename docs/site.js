const page = document.documentElement;
const system = matchMedia("(prefers-color-scheme: dark)");
const modes = document.querySelectorAll("[data-mode]");
const examples = document.querySelectorAll("[data-view]");
const shot = document.querySelector("#screen");
const zoom = document.querySelector("dialog");
const captions = {
  blender:
    "Move a control in Blender, then click back into the terminal to run tests.",
  skyport:
    "Make a space your own with an animated custom theme written in Python.",
  mobile:
    "Pair an iPhone to see alerts and interact with the terminals you choose.",
};
let mode = "light";
try {
  const saved = localStorage.getItem("yam-mode");
  if (["light", "auto", "dark"].includes(saved)) mode = saved;
} catch {}
function display() {
  const theme = mode === "auto" ? (system.matches ? "dark" : "light") : mode;
  page.dataset.color = theme;
  modes.forEach((button) =>
    button.setAttribute("aria-pressed", button.dataset.mode === mode),
  );
  examples.forEach((button) =>
    button.setAttribute(
      "aria-pressed",
      button.dataset.view === shot.dataset.art,
    ),
  );
  for (const img of document.querySelectorAll("img[data-art]")) {
    const name = img.dataset.art;
    const ext = name === "skyport" ? "gif" : "png";
    img.src = "gallery/" + name + "-" + theme + "." + ext;
  }
  if (zoom.open) zoom.querySelector("img").src = shot.src;
}
modes.forEach(
  (button) =>
    (button.onclick = () => {
      mode = button.dataset.mode;
      try {
        localStorage.setItem("yam-mode", mode);
      } catch {}
      display();
    }),
);
examples.forEach(
  (button) =>
    (button.onclick = () => {
      shot.dataset.art = button.dataset.view;
      shot.alt = document.querySelector("#caption").textContent =
        captions[shot.dataset.art];
      display();
    }),
);
document.querySelector("#expand").onclick = () => {
  const img = zoom.querySelector("img");
  img.src = shot.src;
  img.alt = shot.alt;
  zoom.showModal();
};
zoom.onclick = (event) => {
  if (event.target === zoom) zoom.close();
};
system.addEventListener("change", display);
display();
