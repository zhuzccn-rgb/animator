//// Animator -- an application for program-generated drawings.

import builtins
import data
import drawing
import editor
import errors
import gleam/dict.{type Dict}
import gleam/float
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import lustre
import lustre/attribute as attr
import lustre/effect.{type Effect}
import lustre/element.{type Element}
import lustre/element/html
import lustre/element/svg
import lustre/event
import parser
import render
import shape.{type Path}
import ski.{type Keys, type Run}

/// Your app's public address, once you've deployed it in Problem 13, such as
/// "https://your-username.github.io/animator/".
pub const public_url = "https://zhuzccn-rgb.github.io/animator/"

/// Set to True if you would like your app's URL included in the course gallery.
pub const include_app_in_gallery = False

/// A link to your video from Problem 14, which anyone with the link can watch.
pub const video_url = ""

/// Set to True if you would like your video included in the course gallery.
pub const include_video_in_gallery = False

// Source a newly named drawing starts from. The library's examples are what a
// fresh browser opens.
const default_code =
  "fn draw(shape_slider: Int) -> List(Path) {\n  [Path(Line(Point(0, 0), Point(100, 100)), 0, 10, 2)]\n}\n"

// Stroke colour for every path. Drawings have no colour of their own yet.
const stroke_color = "#e8d8b0"

// shape_slider is an Int argument of draw, in [0, 100].
const shape_min = 0

const shape_max = 100

// Speed is a multiple of normal speed. 1.0 is normal, 0 pauses, and a negative
// rate plays the drawing backward.
const speed_min = -3.0

const speed_max = 3.0

// ── Model ──────────────────────────────────────────────────────────────────────

pub type Model {
  Model(
    // The code in the editor.
    source: String,
    // Whether the code editor is shown.
    code_open: Bool,
    output: String,
    // The value passed to draw as shape_slider.
    shape_slider: Int,
    // The canvas clock rate, forwarded to render.set_speed.
    speed: Float,
    // The open drawing, and every drawing the menu can select.
    drawing: String,
    drawings: List(#(String, String)),
    // The ski run on the current surface, if a game is in progress.
    skiing: Option(Run),
    keys: Keys,
    // 1 shows the whole drawing. (view_x, view_y) is the world point in the middle.
    view_zoom: Float,
    view_x: Float,
    view_y: Float,
    // Seconds on the current run, and each drawing's fastest finish.
    elapsed: Float,
    bests: Dict(String, Float),
  )
}

pub type Msg {
  SetCode(String)
  // The shape and speed sliders report their value as text.
  SetShapeSlider(String)
  SetSpeed(String)
  // The drawing menu reports the chosen name, or data.new_drawing.
  SelectDrawing(String)
  CreateDrawing(String)
  StartSki
  StopSki
  SkiDown(String)
  SkiUp(String)
  SkiJump
  SkiFrame(Float)
  SetView(Float, Float, Float)

  // Layout controls
  ToggleCode
}

// ── Init ───────────────────────────────────────────────────────────────────────

pub fn init(_flags: Nil) -> #(Model, Effect(Msg)) {
  let #(drawing, drawings, bests) = data.load()
  let source = data.lookup(drawings, drawing)
  #(
    Model(
      source: source,
      code_open: True,
      output: "",
      shape_slider: 0,
      speed: 1.0,
      drawing: drawing,
      drawings: drawings,
      skiing: None,
      keys: ski.keys_empty(),
      view_zoom: 1.0,
      view_x: 0.0,
      view_y: 0.0,
      elapsed: 0.0,
      bests: bests,
    ),
    // Effects that happen automatically at the start go here.
    effect.batch([
      show_source(source),
      ski.install_keys(SkiDown, SkiUp, fn() { SkiJump }),
      render.install_viewport(SetView),
    ]),
  )
}

// Put source in the editor and evaluate it. Mounting alone does not animate.
fn show_source(source: String) -> Effect(Msg) {
  effect.batch([
    editor.mount(source, SetCode),
    effect.from(fn(dispatch) { dispatch(SetCode(source)) }),
  ])
}

// Parse and evaluate a draw function at the given shape-slider value, returning
// the rendered paths on success, or a human-readable message on failure.
fn run_source(shape_slider: Int, source: String) -> Result(List(Path), String) {
  case parser.parse_program(source, builtins.global_frame()) {
    Error(msg) -> Error(msg)
    Ok(program) ->
      drawing.try_draw(shape_slider, program)
      // Convert Error(EvalError) to Error(String) with a useful error message.
      |> result.map_error(errors.error_message)
  }
}

// ── Update ─────────────────────────────────────────────────────────────────────

pub fn update(model: Model, msg: Msg) -> #(Model, Effect(Msg)) {
  case msg {
    ToggleCode -> #(Model(..model, code_open: !model.code_open), effect.none())

    // After each keystroke in the editor, evaluate user code at the current
    // shape-slider value. A successful drawing plays from the start at the
    // speed slider's rate; the canvas clock stops on its own when the last
    // path finishes. A broken edit keeps the previous drawing and shows the error.
    SetCode(text) -> {
      let drawings = data.put_source(model.drawings, model.drawing, text)
      let model = Model(..model, source: text, drawings: drawings)
      let save =
        effect.from(fn(_) {
          data.save(model.drawing, model.drawings, model.bests)
        })
      case run_source(model.shape_slider, text) {
        Ok(paths) -> #(
          Model(..model, output: ""),
          effect.batch([play_drawing(paths, model.speed), save]),
        )
        Error(message) -> #(Model(..model, output: message), save)
      }
    }

    // Choosing a drawing loads its source into the editor. The last option
    // asks for a name; cancelling leaves the open drawing where it was.
    SelectDrawing(name) ->
      case name == data.new_drawing {
        True -> #(model, prompt_for_drawing(model.drawing))
        False -> open_drawing(model, name)
      }

    CreateDrawing(name) -> {
      let name = string.trim(name)
      case name == "" || name == data.new_drawing {
        True -> #(model, effect.none())
        False ->
          case list.key_find(model.drawings, name) {
            Ok(_) -> open_drawing(model, name)
            Error(_) -> {
              let drawings =
                list.append(model.drawings, [#(name, default_code)])
              open_drawing(Model(..model, drawings: drawings), name)
            }
          }
      }
    }

    // Dragging the shape slider re-runs draw. set_drawing keeps the clock, so
    // a finished drawing shows the new shape complete instead of replaying.
    SetShapeSlider(text) -> {
      let shape_slider = clamp_shape(text, model.shape_slider)
      let model = Model(..model, shape_slider: shape_slider)
      case run_source(shape_slider, model.source) {
        Ok(paths) -> #(Model(..model, output: ""), replace_drawing(paths))
        Error(msg) -> #(Model(..model, output: msg), effect.none())
      }
    }

    StartSki ->
      case run_source(model.shape_slider, model.source) {
        Error(message) -> #(
          Model(..model, output: message, skiing: None),
          ski.stop_frames(),
        )
        Ok(paths) ->
          case ski.begin(paths) {
            Error(_) -> #(
              Model(
                ..model,
                output: "Draw at least one line to make a ski slope.",
                skiing: None,
              ),
              ski.stop_frames(),
            )
            Ok(run) -> #(
              Model(
                ..model,
                output: "",
                skiing: Some(run),
                keys: ski.keys_empty(),
                elapsed: 0.0,
              ),
              effect.batch([ski.start_frames(SkiFrame), ski.release_focus()]),
            )
          }
      }

    StopSki -> {
      let elapsed = case model.skiing {
        Some(run) if run.arrived -> model.elapsed
        _ -> 0.0
      }
      #(
        Model(
          ..model,
          skiing: None,
          keys: ski.keys_empty(),
          elapsed: elapsed,
        ),
        ski.stop_frames(),
      )
    }

    SkiDown(key) -> #(
      Model(..model, keys: ski.key_set(model.keys, key, True)),
      effect.none(),
    )

    SkiUp(key) -> #(
      Model(..model, keys: ski.key_set(model.keys, key, False)),
      effect.none(),
    )

    SkiJump ->
      case model.skiing {
        None -> #(model, effect.none())
        Some(run) -> #(
          Model(..model, skiing: Some(ski.jump(run))),
          effect.none(),
        )
      }

    SetView(zoom, x, y) -> #(
      Model(..model, view_zoom: zoom, view_x: x, view_y: y),
      effect.from(fn(_) { render.set_viewport(zoom, x, y) }),
    )

    SkiFrame(dt) ->
      case model.skiing {
        None -> #(model, ski.stop_frames())
        Some(run) -> {
          let next = ski.step(run, model.keys, dt)
          let elapsed = case run.arrived {
            True -> model.elapsed
            False -> model.elapsed +. dt
          }
          let #(bests, save) = case run.arrived, next.arrived {
            False, True -> note_best(model, elapsed)
            _, _ -> #(model.bests, effect.none())
          }
          #(
            Model(
              ..model,
              skiing: Some(next),
              elapsed: elapsed,
              bests: bests,
            ),
            save,
          )
        }
      }

    // The speed slider sets the clock rate directly, including negative rates.
    SetSpeed(text) -> {
      let speed = clamp_speed(text, model.speed)
      #(
        Model(..model, speed: speed),
        effect.from(fn(_) { render.set_speed(speed) }),
      )
    }
  }
}

// ── View ──────────────────────────────────────────────────────────────────
//
// Two side-by-side panes: the code editor on the left and its rendered output on
// the right. The code column can be hidden to expand the right pane.

pub fn view(model: Model) -> Element(Msg) {
  let app_class = case model.code_open {
    True -> "app"
    False -> "app code-hidden"
  }
  // The code column still exists even when hidden (CSS collapses it) so the
  // mounted CodeMirror editor keeps its state across show/hide.
  html.div([attr.class(app_class)], [
    html.div([attr.class("code-col")], [
      editor.view_panel(ToggleCode),
    ]),
    view_anim(model),
  ])
}

fn rendered_paths(paths: List(Path)) -> List(render.RenderPath) {
  list.map(paths, fn(path) { render.render_path(path, stroke_color) })
}

// Play paths from an empty canvas at the given speed. set_drawing keeps the
// current clock, so reset_clock is what makes a new drawing animate instead of
// appearing already finished. The clock itself holds still once the last
// path's end time is reached.
fn play_drawing(paths: List(Path), speed: Float) -> Effect(Msg) {
  let rendered = rendered_paths(paths)
  effect.from(fn(_) {
    render.set_drawing(rendered)
    render.reset_clock()
    render.set_speed(speed)
  })
}

// Swap in a new drawing without touching the clock or the speed. Used when
// only shape_slider changed.
fn replace_drawing(paths: List(Path)) -> Effect(Msg) {
  let rendered = rendered_paths(paths)
  effect.from(fn(_) { render.set_drawing(rendered) })
}

fn clamp_shape(text: String, fallback: Int) -> Int {
  case int.parse(text) {
    Error(_) -> fallback
    Ok(n) -> int.clamp(n, shape_min, shape_max)
  }
}

fn clamp_speed(text: String, fallback: Float) -> Float {
  case parse_rate(text) {
    Error(_) -> fallback
    Ok(rate) -> float.clamp(rate, speed_min, speed_max)
  }
}

// A range input reports a whole number without a decimal point ("-3", "3").
// float.parse only accepts strings that contain a decimal point, so try an
// integer as well.
fn parse_rate(text: String) -> Result(Float, Nil) {
  case float.parse(text) {
    Ok(rate) -> Ok(rate)
    Error(_) -> result.map(int.parse(text), int.to_float)
  }
}

fn view_anim(model: Model) -> Element(Msg) {
  html.div([attr.class("canvas-area")], [
    html.div([attr.class("stage-wrap")], [
      view_reveal_code(model),
      html.div([attr.class("stage"), attr.id("drawing-stage")], [
        html.canvas([attr.id("animation-canvas"), attr.class("canvas")]),
        view_ski(model),
        view_fireworks(model),
      ]),
      view_output(model),
    ]),
    html.div([attr.class("dock")], [
      view_controls(model),
      view_ski_hud(model),
      html.p([attr.class("view-hint")], [
        html.text("Scroll or pinch to zoom. Drag to move. Double-click to reset."),
      ]),
    ]),
  ])
}

fn open_drawing(model: Model, name: String) -> #(Model, Effect(Msg)) {
  case name == model.drawing {
    True -> #(model, effect.none())
    False ->
      case list.key_find(model.drawings, name) {
        Error(_) -> #(model, effect.none())
        Ok(source) -> {
          let model = Model(..model, drawing: name, source: source)
          let #(model, relaunched) = case model.skiing {
            None -> #(Model(..model, elapsed: 0.0), effect.none())
            Some(_) -> relaunch_ski(model)
          }
          #(model, effect.batch([show_source(source), relaunched]))
        }
      }
  }
}

fn prompt_for_drawing(current: String) -> Effect(Msg) {
  effect.from(fn(dispatch) {
    case string.trim(data.prompt_drawing_name()) {
      "" -> data.keep_drawing_selected(current)
      name -> dispatch(CreateDrawing(name))
    }
  })
}

fn view_controls(model: Model) -> Element(Msg) {
  html.div([attr.class("controls")], [
    view_drawing_select(model),
    slider(
      label: "shape " <> int.to_string(model.shape_slider),
      id: "shape-slider",
      test_id: "shape-slider",
      min: int.to_string(shape_min),
      max: int.to_string(shape_max),
      step: "1",
      value: int.to_string(model.shape_slider),
      on_input: SetShapeSlider,
    ),
    view_score(model),
    view_ski_button(model),
    slider(
      label: "speed " <> speed_label(model.speed),
      id: "speed-slider",
      test_id: "speed-slider",
      min: float.to_string(speed_min),
      max: float.to_string(speed_max),
      step: "0.1",
      value: speed_label(model.speed),
      on_input: SetSpeed,
    ),
  ])
}

fn view_drawing_select(model: Model) -> Element(Msg) {
  let options =
    list.map(model.drawings, fn(drawing) {
      let #(name, _) = drawing
      html.option(
        [attr.value(name), attr.selected(name == model.drawing)],
        name,
      )
    })
  html.label(
    [attr.class("control drawing-picker"), attr.for("drawing-select")],
    [
      html.span([], [html.text("drawing")]),
      html.select(
        [
          attr.id("drawing-select"),
          attr.attribute("data-test-id", "drawing-select"),
          attr.value(model.drawing),
          event.on_change(SelectDrawing),
        ],
        list.append(options, [
          html.option([attr.value(data.new_drawing)], "New drawing…"),
        ]),
      ),
    ],
  )
}

fn slider(
  label label: String,
  id id: String,
  test_id test_id: String,
  min min: String,
  max max: String,
  step step: String,
  value value: String,
  on_input on_input: fn(String) -> Msg,
) -> Element(Msg) {
  html.label([attr.class("control"), attr.for(id)], [
    html.span([], [html.text(label)]),
    html.input([
      attr.id(id),
      attr.type_("range"),
      attr.min(min),
      attr.max(max),
      attr.step(step),
      attr.value(value),
      attr.attribute("data-test-id", test_id),
      event.on_input(on_input),
      event.on_change(on_input),
    ]),
  ])
}

// One decimal place, so the speed slider's displayed value stays stable while
// it is dragged. Negative rates keep their sign, including -0.5.
fn speed_label(speed: Float) -> String {
  let scaled = float.round(speed *. 10.0)
  let sign = case scaled < 0 {
    True -> "-"
    False -> ""
  }
  let abs = int.absolute_value(scaled)
  sign <> int.to_string(abs / 10) <> "." <> int.to_string(abs % 10)
}

fn note_best(
  model: Model,
  elapsed: Float,
) -> #(Dict(String, Float), Effect(Msg)) {
  let better = case dict.get(model.bests, model.drawing) {
    Error(_) -> True
    Ok(best) -> elapsed <. best
  }
  case better && elapsed >. 0.0 {
    False -> #(model.bests, effect.none())
    True -> {
      let bests = dict.insert(model.bests, model.drawing, elapsed)
      #(
        bests,
        effect.from(fn(_) { data.save(model.drawing, model.drawings, bests) }),
      )
    }
  }
}

fn view_score(model: Model) -> Element(Msg) {
  html.div([attr.class("scoreboard")], [
    html.span([], [html.text("time " <> format_time(model.elapsed))]),
    html.span([], [html.text("best " <> best_label(model))]),
  ])
}

fn best_label(model: Model) -> String {
  case dict.get(model.bests, model.drawing) {
    Ok(best) -> format_time(best)
    Error(_) -> "—"
  }
}

fn format_time(seconds: Float) -> String {
  let tenths = int.absolute_value(float.round(seconds *. 10.0))
  let whole = tenths / 10
  let frac = tenths % 10
  let mins = whole / 60
  let secs = whole % 60
  int.to_string(mins)
  <> ":"
  <> pad2(secs)
  <> "."
  <> int.to_string(frac)
}

fn pad2(n: Int) -> String {
  case n < 10 {
    True -> "0" <> int.to_string(n)
    False -> int.to_string(n)
  }
}

fn view_ski_button(model: Model) -> Element(Msg) {
  let #(label, msg) = case model.skiing {
    Some(_) -> #("Stop skiing", StopSki)
    None -> #("Ski this drawing", StartSki)
  }
  html.button(
    [
      attr.class("ski-btn"),
      attr.type_("button"),
      event.on_click(msg),
    ],
    [html.text(label)],
  )
}

fn view_ski(model: Model) -> Element(Msg) {
  case model.skiing {
    None -> element.none()
    Some(run) ->
      svg.svg(
        [
          attr.class("ski-overlay"),
          attr.attribute("viewBox", view_box(model)),
        ],
        list.flatten([
          [
            svg.polyline([
              attr.attribute("points", polyline_points(run.points)),
              attr.attribute("fill", "none"),
              attr.attribute("stroke", "#89ddff"),
              attr.attribute("stroke-width", "4"),
              attr.attribute("stroke-linejoin", "round"),
              attr.attribute("stroke-linecap", "round"),
            ]),
            view_flag(run.destination),
            view_skier(run),
          ],
          view_spikes(run.obstacles),
          force_arrow(run.position, run.gravity, "#ff6b6b"),
          force_arrow(run.position, run.normal, "#82aaff"),
          force_arrow(run.position, run.control, "#c3e88d"),
          force_arrow(run.position, run.snow, "#ffcb6b"),
          force_arrow(run.position, run.drag, "#c792ea"),
          force_arrow(run.position, run.net, "#ffffff"),
        ]),
      )
  }
}

fn relaunch_ski(model: Model) -> #(Model, Effect(Msg)) {
  case run_source(model.shape_slider, model.source) {
    Error(message) -> #(
      Model(..model, skiing: None, output: message),
      ski.stop_frames(),
    )
    Ok(paths) ->
      case ski.begin(paths) {
        Error(_) -> #(
          Model(
            ..model,
            skiing: None,
            output: "Draw at least one line to make a ski slope.",
          ),
          ski.stop_frames(),
        )
        Ok(run) -> #(
          Model(..model, skiing: Some(run), output: "", elapsed: 0.0),
          ski.start_frames(SkiFrame),
        )
      }
  }
}

fn view_skier(run: Run) -> Element(Msg) {
  let offset = ski.rider_offset(run)
  svg.circle([
    attr.attribute("cx", num(run.position.x +. offset.x)),
    attr.attribute("cy", num(run.position.y +. offset.y)),
    attr.attribute("r", "8"),
    attr.attribute("fill", "#ffffff"),
    attr.attribute("stroke", "#1a1a2e"),
    attr.attribute("stroke-width", "2"),
  ])
}

fn view_spikes(obstacles: List(ski.Obstacle)) -> List(Element(Msg)) {
  list.filter_map(obstacles, fn(obstacle) {
    case obstacle.cleared {
      True -> Error(Nil)
      False ->
        Ok(
          svg.polygon([
            attr.attribute(
              "points",
              num(obstacle.left.x)
                <> ","
                <> num(obstacle.left.y)
                <> " "
                <> num(obstacle.right.x)
                <> ","
                <> num(obstacle.right.y)
                <> " "
                <> num(obstacle.tip.x)
                <> ","
                <> num(obstacle.tip.y),
            ),
            attr.attribute("fill", "#ff5a7a"),
            attr.attribute("stroke", "#ffd0da"),
            attr.attribute("stroke-width", "1.5"),
          ]),
        )
    }
  })
}

fn view_flag(at: shape.Point) -> Element(Msg) {
  svg.g([], [
    svg.line([
      attr.attribute("x1", num(at.x)),
      attr.attribute("y1", num(at.y)),
      attr.attribute("x2", num(at.x)),
      attr.attribute("y2", num(at.y -. 28.0)),
      attr.attribute("stroke", "#ff6b6b"),
      attr.attribute("stroke-width", "2"),
    ]),
    svg.polygon([
      attr.attribute(
        "points",
        num(at.x)
          <> ","
          <> num(at.y -. 28.0)
          <> " "
          <> num(at.x +. 16.0)
          <> ","
          <> num(at.y -. 22.0)
          <> " "
          <> num(at.x)
          <> ","
          <> num(at.y -. 16.0),
      ),
      attr.attribute("fill", "#ff6b6b"),
    ]),
  ])
}

fn force_arrow(
  from: shape.Point,
  force: ski.Vec,
  color: String,
) -> List(Element(Msg)) {
  case ski.magnitude(force) <. 15.0 {
    True -> []
    False -> {
      let x2 = from.x +. force.x *. ski.arrow_scale
      let y2 = from.y +. force.y *. ski.arrow_scale
      [
        svg.line([
          attr.attribute("x1", num(from.x)),
          attr.attribute("y1", num(from.y)),
          attr.attribute("x2", num(x2)),
          attr.attribute("y2", num(y2)),
          attr.attribute("stroke", color),
          attr.attribute("stroke-width", "3"),
          attr.attribute("stroke-linecap", "round"),
        ]),
        svg.circle([
          attr.attribute("cx", num(x2)),
          attr.attribute("cy", num(y2)),
          attr.attribute("r", "4"),
          attr.attribute("fill", color),
        ]),
      ]
    }
  }
}

fn view_ski_hud(model: Model) -> Element(Msg) {
  case model.skiing {
    None -> element.none()
    Some(run) -> {
      let status = case run.arrived {
        True -> "Finish! " <> format_time(model.elapsed)
        False ->
          format_time(model.elapsed)
          <> "  ·  "
          <> speed_label(run.speed)
          <> " m/s"
      }
      html.div([attr.class("ski-hud")], [
        html.div([attr.class("ski-status")], [html.text(status)]),
        html.p([], [
          html.text(
            "W brakes uphill, S pushes downhill. Space jumps. A taller spike needs a higher hop or a slower pass.",
          ),
        ]),
        readout("Gravity", "#ff6b6b", run.gravity),
        readout("Normal", "#82aaff", run.normal),
        readout("Push", "#c3e88d", run.control),
        readout("Snow", "#ffcb6b", run.snow),
        readout("Air", "#c792ea", run.drag),
        readout("Net", "#ffffff", run.net),
      ])
    }
  }
}

fn view_fireworks(model: Model) -> Element(Msg) {
  case model.skiing {
    Some(run) if run.arrived ->
      html.div([attr.class("fireworks")], [
        html.div([attr.class("burst b1")], []),
        html.div([attr.class("burst b2")], []),
        html.div([attr.class("burst b3")], []),
        html.div([attr.class("finish-banner")], [html.text("Finish!")]),
      ])
    _ -> element.none()
  }
}

fn readout(name: String, color: String, force: ski.Vec) -> Element(Msg) {
  html.div([attr.class("ski-readout")], [
    html.span([attr.attribute("style", "color:" <> color)], [html.text(name)]),
    html.span([], [
      html.text(int.to_string(float.round(ski.magnitude(force))) <> " N"),
    ]),
  ])
}

fn polyline_points(points: List(shape.Point)) -> String {
  list.fold(points, "", fn(acc, point) {
    acc <> num(point.x) <> "," <> num(point.y) <> " "
  })
}

fn num(value: Float) -> String {
  float.to_string(value)
}

fn view_box(model: Model) -> String {
  let span = 1000.0 /. model.view_zoom
  let x = model.view_x -. span /. 2.0
  let y = model.view_y -. span /. 2.0
  num(x) <> " " <> num(y) <> " " <> num(span) <> " " <> num(span)
}

fn view_output(model: Model) -> Element(Msg) {
  case model.output {
    "" -> element.none()
    message -> html.pre([attr.class("output")], [html.text(message)])
  }
}

// The button that brings the code column back, overlaid on the top-left of the
// right pane. Nothing is rendered while the column is already showing (its own
// header holds the button that hides it).
fn view_reveal_code(model: Model) -> Element(Msg) {
  case model.code_open {
    True -> element.none()
    False ->
      html.button(
        [
          attr.class("icon-btn reveal-code"),
          attr.attribute("title", "Show code"),
          event.on_click(ToggleCode),
        ],
        [html.text("⟩")],
      )
  }
}

// ── Main ───────────────────────────────────────────────────────────────────────

pub fn main() -> Nil {
  let app = lustre.application(init, update, view)
  let assert Ok(_) = lustre.start(app, "#app", Nil)
  Nil
}
