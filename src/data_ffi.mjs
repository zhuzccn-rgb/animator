// The browser features behind data.gleam.

import { Result$Ok, Result$Error, toList } from "./gleam.mjs";

// localStorage can be missing, or throw when the browser blocks it for this
// site. A write can also throw when the site is out of space.
function storage() {
  try {
    const stored = globalThis.localStorage;
    return stored ? stored : null;
  } catch {
    return null;
  }
}

export function storageGet(key) {
  try {
    const stored = storage();
    if (!stored) return Result$Error(undefined);
    const value = stored.getItem(key);
    return value === null ? Result$Error(undefined) : Result$Ok(value);
  } catch {
    return Result$Error(undefined);
  }
}

export function storageSet(key, value) {
  try {
    const stored = storage();
    if (!stored) return;
    stored.setItem(key, value);
  } catch (error) {
    console.error(`Couldn't save: ${error.message}`);
  }
}

export function storageRemove(key) {
  try {
    const stored = storage();
    if (!stored) return;
    stored.removeItem(key);
  } catch (error) {
    console.error(`Couldn't remove saved drawing: ${error.message}`);
  }
}

// Every key currently in localStorage, or an empty list if storage is blocked.
export function storageKeys() {
  try {
    const stored = storage();
    if (!stored) return toList([]);
    const keys = [];
    for (let i = 0; i < stored.length; i++) {
      const key = stored.key(i);
      if (key !== null) keys.push(key);
    }
    return toList(keys);
  } catch {
    return toList([]);
  }
}

// Ask the user to name a new drawing; "" (empty string) means they cancelled.
export function promptDrawingName() {
  const name = window.prompt("Name for the new drawing:");
  return name === null ? "" : name;
}

// The menu jumps to "New drawing…" before the prompt returns. If the user
// cancels, put the open drawing back; a model-only update would not, because
// the chosen value never changed.
export function keepDrawingSelected(name) {
  const select = document.querySelector('[data-test-id="drawing-select"]');
  if (select) select.value = name;
}
