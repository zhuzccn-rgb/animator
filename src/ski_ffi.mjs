// Keyboard and clock for the ski game. Listeners are installed once; each
// start replaces the frame callback, and stop ends the animation frame loop
// so a finished or closed game does not keep scheduling frames.

let onDown = () => {};
let onUp = () => {};
let onJump = () => {};
let onFrame = () => {};
let listening = false;
let running = false;

function isTyping(event) {
  const target = event.target;
  if (!target || !target.tagName) return false;
  const tag = target.tagName;
  if (tag === "INPUT" || tag === "TEXTAREA" || tag === "SELECT") return true;
  if (target.isContentEditable) return true;
  return Boolean(target.closest && target.closest(".cm-editor"));
}

function letter(event) {
  const key = event.key;
  if (!key || key.length !== 1) return "";
  const lower = key.toLowerCase();
  if (lower === "w" || lower === "a" || lower === "s" || lower === "d") return lower;
  return "";
}

function isSpace(event) {
  return event.code === "Space" || event.key === " ";
}

// A focused Ski button treats Space as another click, which stops the run.
function dropButtonFocus() {
  const el = document.activeElement;
  if (el && el.tagName === "BUTTON" && typeof el.blur === "function") el.blur();
}

export function blurActive() {
  const el = document.activeElement;
  if (el && el !== document.body && typeof el.blur === "function") el.blur();
}

export function installKeys(down, up, jump) {
  onDown = down;
  onUp = up;
  onJump = jump;
  if (listening) return;
  listening = true;
  window.addEventListener("keydown", (event) => {
    if (isTyping(event)) return;
    if (isSpace(event)) {
      if (event.repeat) return;
      event.preventDefault();
      dropButtonFocus();
      onJump();
      return;
    }
    const key = letter(event);
    if (key === "") return;
    event.preventDefault();
    onDown(key);
  }, true);
  window.addEventListener("keyup", (event) => {
    const key = letter(event);
    if (key === "") return;
    onUp(key);
  });
  window.addEventListener("blur", () => {
    onUp("w");
    onUp("a");
    onUp("s");
    onUp("d");
  });
}

export function startLoop(frame) {
  onFrame = frame;
  if (running) return;
  running = true;
  let last = performance.now();
  const tick = (now) => {
    if (!running) return;
    const dt = Math.min(0.05, Math.max(0, (now - last) / 1000));
    last = now;
    onFrame(dt);
    requestAnimationFrame(tick);
  };
  requestAnimationFrame(tick);
}

export function stopLoop() {
  running = false;
}
