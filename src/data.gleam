//// The library of saved drawings. A drawing is a name and the source of its draw
//// function.
////
//// The built-in examples always appear. localStorage keeps only what a browser
//// has changed: the open drawing's name, edited examples, and drawings the user
//// added. One entry holds that whole library, and saving drops unchanged
//// examples plus any leftover keys from older layouts, so closed drawings do
//// not accumulate.

import examples
import gleam/dict.{type Dict}
import gleam/dynamic/decode
import gleam/json
import gleam/list
import gleam/result
import gleam/string

// ── localStorage (data_ffi.mjs) ───────────────────────────────────────────────

/// The string stored in localStorage under key, or an Error if there isn't one.
@external(javascript, "./data_ffi.mjs", "storageGet")
pub fn storage_get(key: String) -> Result(String, Nil)

/// Store value in localStorage under key, replacing anything already there. If that
/// isn't possible, this logs the reason to the browser console.
@external(javascript, "./data_ffi.mjs", "storageSet")
pub fn storage_set(key: String, value: String) -> Nil

/// Remove key from localStorage. Missing keys and blocked storage are ignored.
@external(javascript, "./data_ffi.mjs", "storageRemove")
pub fn storage_remove(key: String) -> Nil

/// Every key in localStorage, or an empty list if storage can't be read.
@external(javascript, "./data_ffi.mjs", "storageKeys")
pub fn storage_keys() -> List(String)

// The one key the library uses. Older per-drawing keys are removed on save.
const library_key = "animator.library"

// Value of the select option that asks for a new name. It is not a drawing.
pub const new_drawing = "\u{1}"

// ── The new-drawing prompt (data_ffi.mjs) ─────────────────────────────────────

/// Prompt the user to name a new drawing; "" (empty string) means they
/// cancelled or left it blank.
@external(javascript, "./data_ffi.mjs", "promptDrawingName")
pub fn prompt_drawing_name() -> String

/// Point the drawing menu back at name. Used when the new-drawing prompt is
/// cancelled, so the menu doesn't stay on "New drawing…".
@external(javascript, "./data_ffi.mjs", "keepDrawingSelected")
pub fn keep_drawing_selected(name: String) -> Nil

// ── Load and save ─────────────────────────────────────────────────────────────

/// The drawings to show, and the name of the one to open. A browser with
/// nothing saved starts at the first example.
pub fn load() -> #(String, List(#(String, String)), Dict(String, Float)) {
  let saved = read_saved()
  let drawings = merge(saved.1)
  let selected = choose(saved.0, drawings)
  let bests = saved.2
  save(selected, drawings, bests)
  #(selected, drawings, bests)
}

/// The source of name, or of the first drawing when name isn't in the library.
pub fn lookup(drawings: List(#(String, String)), name: String) -> String {
  case list.key_find(drawings, name) {
    Ok(source) -> source
    Error(_) ->
      case list.first(drawings) {
        Ok(#(_, source)) -> source
        Error(_) -> ""
      }
  }
}

/// The library with name's source replaced, or with name added at the end.
pub fn put_source(
  drawings: List(#(String, String)),
  name: String,
  source: String,
) -> List(#(String, String)) {
  let #(found, updated) =
    list.map_fold(over: drawings, from: False, with: fn(found, drawing) {
      case drawing {
        #(n, _) if n == name -> #(True, #(name, source))
        _ -> #(found, drawing)
      }
    })
  case found {
    True -> updated
    False -> list.append(updated, [#(name, source)])
  }
}

/// Write the library, keeping only drawings whose source differs from the
/// built-in example of the same name. An unchanged library opened on the first
/// example is removed entirely. Keys left by older storage layouts are removed
/// too.
pub fn save(
  selected: String,
  drawings: List(#(String, String)),
  bests: Dict(String, Float),
) -> Nil {
  case payload(selected, drawings, bests) {
    "" -> storage_remove(library_key)
    text ->
      case storage_get(library_key) {
        Ok(current) if current == text -> Nil
        _ -> storage_set(library_key, text)
      }
  }
  drop_orphans()
}

// ── Compacting ────────────────────────────────────────────────────────────────

fn payload(
  selected: String,
  drawings: List(#(String, String)),
  bests: Dict(String, Float),
) -> String {
  let changed = list.filter(drawings, keeps_custom)
  let times =
    dict.to_list(bests)
    |> list.filter(fn(entry) {
      let #(name, time) = entry
      usable_name(name) && time >. 0.0
    })
  case changed, times, selected == first_name(examples.all) {
    [], [], True -> ""
    _, _, _ ->
      json.preprocessed_array([
        json.string(selected),
        json.array(changed, of: encode_drawing),
        json.array(times, of: encode_best),
      ])
      |> json.to_string
  }
}

fn encode_best(entry: #(String, Float)) -> json.Json {
  let #(name, time) = entry
  json.preprocessed_array([json.string(name), json.float(time)])
}

fn encode_drawing(drawing: #(String, String)) -> json.Json {
  let #(name, source) = drawing
  json.preprocessed_array([json.string(name), json.string(source)])
}

// A drawing is worth storing when it isn't an unchanged example.
fn keeps_custom(drawing: #(String, String)) -> Bool {
  let #(name, source) = drawing
  case usable_name(name) {
    False -> False
    True ->
      case list.key_find(examples.all, name) {
        Ok(original) -> source != original
        Error(_) -> True
      }
  }
}

fn usable_name(name: String) -> Bool {
  let name = string.trim(name)
  name != "" && name != new_drawing
}

fn first_name(drawings: List(#(String, String))) -> String {
  case list.first(drawings) {
    Ok(#(name, _)) -> name
    Error(_) -> ""
  }
}

// Keys this module no longer writes. The live library key is not one of them.
fn drop_orphans() -> Nil {
  list.each(storage_keys(), fn(key) {
    case
      key != library_key
      && {
        string.starts_with(key, "animator.drawing.")
        || string.starts_with(key, "animator.library.")
        || key == "animator.drawings"
      }
    {
      True -> storage_remove(key)
      False -> Nil
    }
  })
}

// ── Reading ───────────────────────────────────────────────────────────────────

fn read_saved() -> #(String, List(#(String, String)), Dict(String, Float)) {
  case storage_get(library_key) {
    Error(_) -> #("", [], dict.new())
    Ok(text) ->
      case json.parse(text, saved_decoder()) {
        Ok(saved) -> saved
        Error(_) -> #("", [], dict.new())
      }
  }
}

fn saved_decoder() -> decode.Decoder(
  #(String, List(#(String, String)), Dict(String, Float)),
) {
  use selected <- decode.then(decode.at([0], decode.string))
  use changed <- decode.then(decode.at([1], decode.list(of: drawing_decoder())))
  use bests <- decode.then(bests_decoder())
  decode.success(#(selected, last_wins(changed), bests))
}

// Older libraries stop after the drawings, so a missing score list is empty.
fn bests_decoder() -> decode.Decoder(Dict(String, Float)) {
  decode.one_of(
    decode.at([2], decode.list(of: best_decoder()))
      |> decode.map(clean_bests),
    or: [decode.success(dict.new())],
  )
}

fn best_decoder() -> decode.Decoder(#(String, Float)) {
  use name <- decode.then(decode.at([0], decode.string))
  use time <- decode.then(decode.at([1], decode.float))
  decode.success(#(string.trim(name), time))
}

fn clean_bests(pairs: List(#(String, Float))) -> Dict(String, Float) {
  list.fold(pairs, dict.new(), fn(acc, entry) {
    let #(name, time) = entry
    case usable_name(name) && time >. 0.0 {
      True -> dict.insert(acc, name, time)
      False -> acc
    }
  })
}

fn drawing_decoder() -> decode.Decoder(#(String, String)) {
  use name <- decode.then(decode.at([0], decode.string))
  use source <- decode.then(decode.at([1], decode.string))
  decode.success(#(string.trim(name), source))
}

// Later copies of a name replace earlier ones, and blank names are dropped.
fn last_wins(drawings: List(#(String, String))) -> List(#(String, String)) {
  list.fold(drawings, [], fn(acc, drawing) {
    let #(name, source) = drawing
    case usable_name(name) {
      False -> acc
      True ->
        list.append(
          list.filter(acc, fn(kept) {
            let #(kept_name, _) = kept
            kept_name != name
          }),
          [#(name, source)],
        )
    }
  })
}

// Examples, in their original order, with saved edits applied and any extra
// drawings appended.
fn merge(saved: List(#(String, String))) -> List(#(String, String)) {
  let base =
    list.map(examples.all, fn(example) {
      let #(name, source) = example
      #(name, result.unwrap(list.key_find(saved, name), source))
    })
  let extra =
    list.filter(saved, fn(drawing) {
      let #(name, _) = drawing
      case list.key_find(examples.all, name) {
        Ok(_) -> False
        Error(_) -> True
      }
    })
  list.append(base, extra)
}

fn choose(selected: String, drawings: List(#(String, String))) -> String {
  case list.key_find(drawings, selected) {
    Ok(_) -> selected
    Error(_) -> first_name(drawings)
  }
}
