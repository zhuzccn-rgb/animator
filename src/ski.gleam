//// Ski on the surface of the current drawing.
////
//// The drawn lines are the snow. Connected strokes stay in the order they were
//// drawn, so a spiral is skied as a spiral instead of being flattened.
//// The start is a high point, never next to the bottom of the drawing. The
//// finish is the lowest point reachable from there without a steep climb, and
//// the snow track stops at that flag.
//// Spikes of limited, random size sit on that fall line. Holding one key and
//// staying fast runs into them; a bigger spike has to be passed more slowly.
////
//// Forces use a real skier's scale. The rider plus kit is 80 kg. Gravity is
//// 9.81 m/s² straight down the canvas (positive y). A skier can keep pushing
//// at about a third of body weight, so WASD shares a 280 N budget: holding a
//// key applies that force the whole time it is down, and the slope decides how
//// much of it, and of the weight, changes the speed. Waxed skis on snow are
//// given μ = 0.05, and air resistance is ½ρCdA ≈ 0.15, the drag of a tuck.
//// One world unit is one metre.

import gleam/float
import gleam/int
import gleam/list
import gleam/result
import lustre/effect.{type Effect}
import shape.{type Path, type Point, Line, Point}

const mass = 80.0

const gravity = 9.81

/// Sustained push a skier can apply, about 0.35 × body weight.
const control_budget = 280.0

const mu_kinetic = 0.05

const mu_static = 0.09

/// ½ ρ Cd A for a tucked skier, in N·s²/m².
const drag_coeff = 0.15

/// Endpoints closer than this are the same corner of one stroke.
const join_gap = 2.0

/// Metres. Arrows on the diagram are this long per newton.
pub const arrow_scale = 0.05

/// Spike height, in metres. Random, and never outside this range. A full jump
/// reaches about 22 m, so the tallest spike is cleared only near the top of
/// the hop.
const spike_min = 8.0

const spike_max = 18.0

/// Takeoff speed of a hop, straight off the snow. Apex is v² / (2g) ≈ 22 m.
const jump_speed = 21.0

pub type Vec {
  Vec(x: Float, y: Float)
}

pub type Keys {
  Keys(up: Bool, left: Bool, down: Bool, right: Bool)
}

pub type Obstacle {
  Obstacle(
    arc: Float,
    size: Float,
    left: Point,
    right: Point,
    tip: Point,
    cleared: Bool,
    cooling: Bool,
  )
}

pub type Run {
  Run(
    points: List(Point),
    lengths: List(Float),
    total: Float,
    arc: Float,
    speed: Float,
    position: Point,
    tangent: Vec,
    destination: Point,
    obstacles: List(Obstacle),
    gravity: Vec,
    normal: Vec,
    control: Vec,
    snow: Vec,
    drag: Vec,
    net: Vec,
    arrived: Bool,
    // Metres above the snow, and upward speed. Both zero means on the ground.
    height: Float,
    rise: Float,
  )
}

pub fn keys_empty() -> Keys {
  Keys(up: False, left: False, down: False, right: False)
}

pub fn key_set(keys: Keys, name: String, held: Bool) -> Keys {
  case name {
    "w" -> Keys(..keys, up: held)
    "a" -> Keys(..keys, left: held)
    "s" -> Keys(..keys, down: held)
    "d" -> Keys(..keys, right: held)
    _ -> keys
  }
}

/// Build a run from the drawing, or Error when it has no usable line.
pub fn begin(paths: List(Path)) -> Result(Run, Nil) {
  use points <- result.try(surface(paths))
  let #(points, lengths, total, finish) = choose_course(points)
  case total >. 1.0 {
    False -> Error(Nil)
    True -> {
      let arc = 0.0
      let #(position, tangent) = locate(lengths, points, arc)
      let obstacles = place_obstacles(lengths, points, total, arc, total)
      Ok(apply(
        Run(
          points: points,
          lengths: lengths,
          total: total,
          arc: arc,
          speed: 0.0,
          position: position,
          tangent: tangent,
          destination: finish,
          obstacles: obstacles,
          gravity: Vec(0.0, 0.0),
          normal: Vec(0.0, 0.0),
          control: Vec(0.0, 0.0),
          snow: Vec(0.0, 0.0),
          drag: Vec(0.0, 0.0),
          net: Vec(0.0, 0.0),
          arrived: False,
          height: 0.0,
          rise: 0.0,
        ),
        keys_empty(),
        0.0,
      ))
    }
  }
}

/// Advance the skier by dt seconds. A held key keeps pushing for the whole step.
pub fn step(run: Run, keys: Keys, dt: Float) -> Run {
  let dt = float.clamp(dt, 0.0, 0.05)
  case run.arrived {
    True -> apply(run, keys, 0.0)
    False -> apply(run, keys, dt)
  }
}

/// Leave the snow. Ignored in the air or after the finish.
pub fn jump(run: Run) -> Run {
  case run.arrived || run.height >. 0.2 || run.rise >. 0.0 {
    True -> run
    False -> Run(..run, height: 0.3, rise: jump_speed)
  }
}

/// Where to draw the rider: just above the snow, plus any jump.
pub fn rider_offset(run: Run) -> Vec {
  scale(upward(run.tangent), 8.0 +. run.height)
}

pub fn magnitude(v: Vec) -> Float {
  float.square_root(v.x *. v.x +. v.y *. v.y)
  |> result.unwrap(0.0)
}

// ── Integration ───────────────────────────────────────────────────────────────

fn apply(run: Run, keys: Keys, dt: Float) -> Run {
  let #(_position, tangent) = locate(run.lengths, run.points, run.arc)
  let weight = Vec(0.0, mass *. gravity)
  let control = control_force(keys, tangent)
  let airborne = run.height >. 0.05
  let #(normal, snow, drag, net, speed) = case airborne {
    True -> air_step(run, control, tangent, dt)
    False -> ground_step(run, weight, control, tangent, dt)
  }
  let rise = case airborne || run.rise >. 0.0 {
    True -> run.rise -. gravity *. dt
    False -> 0.0
  }
  let height = case airborne || run.rise >. 0.0 {
    True -> run.height +. rise *. dt
    False -> 0.0
  }
  let #(height, rise) = case height <=. 0.0 {
    True -> #(0.0, 0.0)
    False -> #(height, rise)
  }
  let proposed = float.clamp(run.arc +. speed *. dt, 0.0, run.total)
  let speed = case proposed <=. 0.0 && speed <. 0.0 {
    True -> 0.0
    False ->
      case proposed >=. run.total && speed >. 0.0 {
        True -> 0.0
        False -> speed
      }
  }
  let #(obstacles, speed, arc) =
    hazards(run.obstacles, run.arc, proposed, speed, run.total, height)
  let arrived = arc >=. run.total -. 2.0
  let arc = case arrived {
    True -> run.total
    False -> arc
  }
  let #(position, tangent) = locate(run.lengths, run.points, arc)
  Run(
    ..run,
    arc: arc,
    speed: case arrived {
      True -> 0.0
      False -> speed
    },
    position: position,
    tangent: tangent,
    obstacles: obstacles,
    gravity: weight,
    normal: normal,
    control: control,
    snow: snow,
    drag: drag,
    net: case arrived {
      True -> Vec(0.0, 0.0)
      False -> net
    },
    arrived: arrived,
    height: height,
    rise: rise,
  )
}

// On the snow, weight and the push are split into a slope part and a normal
// part. In the air there is no normal and no snow friction.
fn ground_step(
  run: Run,
  gravity: Vec,
  control: Vec,
  tangent: Vec,
  dt: Float,
) -> #(Vec, Vec, Vec, Vec, Float) {
  let applied = add(gravity, control)
  let along = dot(applied, tangent)
  let normal = sub(scale(tangent, along), applied)
  let n_mag = magnitude(normal)
  let #(snow_parallel, dragging) = resistance(run.speed, along, n_mag)
  let drag_parallel = case dragging {
    True -> 0.0 -. drag_coeff *. run.speed *. float.absolute_value(run.speed)
    False -> 0.0
  }
  let snow = scale(tangent, snow_parallel)
  let drag = scale(tangent, drag_parallel)
  let net_parallel = along +. snow_parallel +. drag_parallel
  #(
    normal,
    snow,
    drag,
    scale(tangent, net_parallel),
    run.speed +. net_parallel /. mass *. dt,
  )
}

fn air_step(
  run: Run,
  control: Vec,
  tangent: Vec,
  dt: Float,
) -> #(Vec, Vec, Vec, Vec, Float) {
  let along = dot(control, tangent)
  let drag_parallel =
    0.0 -. drag_coeff *. run.speed *. float.absolute_value(run.speed)
  let net_parallel = along +. drag_parallel
  #(
    Vec(0.0, 0.0),
    Vec(0.0, 0.0),
    scale(tangent, drag_parallel),
    scale(tangent, net_parallel),
    run.speed +. net_parallel /. mass *. dt,
  )
}

// Snow friction along the tangent, and whether the skier is sliding (so air
// drag applies). Static friction can hold them still on a gentle slope.
fn resistance(speed: Float, parallel: Float, n_mag: Float) -> #(Float, Bool) {
  case float.absolute_value(speed) <. 0.2 {
    True ->
      case float.absolute_value(parallel) <=. mu_static *. n_mag {
        True -> #(0.0 -. parallel, False)
        False -> #(0.0 -. sign_of(parallel) *. mu_kinetic *. n_mag, True)
      }
    False -> #(0.0 -. sign_of(speed) *. mu_kinetic *. n_mag, True)
  }
}

// W brakes up the fall line and S pushes down it, so both do something on a
// slope and on a flat. A and D still nudge left and right. The whole push
// stays inside the 280 N budget.
fn control_force(keys: Keys, tangent: Vec) -> Vec {
  let fall = fall_line(tangent)
  let along = case keys.down, keys.up {
    True, False -> fall
    False, True -> scale(fall, -1.0)
    _, _ -> Vec(0.0, 0.0)
  }
  let side = case keys.right, keys.left {
    True, False -> Vec(1.0, 0.0)
    False, True -> Vec(-1.0, 0.0)
    _, _ -> Vec(0.0, 0.0)
  }
  let sum = add(along, side)
  let mag = magnitude(sum)
  case mag <. 0.001 {
    True -> Vec(0.0, 0.0)
    False -> scale(sum, control_budget /. mag)
  }
}

fn fall_line(tangent: Vec) -> Vec {
  case tangent.y <. 0.0 {
    True -> scale(tangent, -1.0)
    False -> tangent
  }
}

// ── The snow surface ──────────────────────────────────────────────────────────

fn surface(paths: List(Path)) -> Result(List(Point), Nil) {
  let segments = list.filter_map(paths, segment)
  let stroke = longest_stroke(segments)
  case list.length(stroke) >= 2 {
    True -> Ok(stroke)
    False -> Error(Nil)
  }
}

// Join lines that share a corner, keeping draw order. The longest chain is
// the run, so a square spiral stays a square spiral.
fn longest_stroke(segments: List(#(Point, Point))) -> List(Point) {
  list.fold(chains_of(segments), [], fn(best, chain) {
    case path_length(chain) >. path_length(best) {
      True -> chain
      False -> best
    }
  })
}

fn chains_of(segments: List(#(Point, Point))) -> List(List(Point)) {
  case segments {
    [] -> []
    [#(a, b), ..rest] -> {
      let #(chain, unused) = grow(rest, [a, b])
      [chain, ..chains_of(unused)]
    }
  }
}

fn grow(
  unused: List(#(Point, Point)),
  chain: List(Point),
) -> #(List(Point), List(#(Point, Point))) {
  case take_link(unused, chain, []) {
    Error(Nil) -> #(chain, unused)
    Ok(#(extended, rest)) -> grow(rest, extended)
  }
}

fn take_link(
  segs: List(#(Point, Point)),
  chain: List(Point),
  skipped: List(#(Point, Point)),
) -> Result(#(List(Point), List(#(Point, Point))), Nil) {
  case segs {
    [] -> Error(Nil)
    [seg, ..rest] ->
      case extend(seg, chain) {
        Error(Nil) -> take_link(rest, chain, [seg, ..skipped])
        Ok(extended) ->
          Ok(#(extended, list.append(list.reverse(skipped), rest)))
      }
  }
}

fn extend(
  seg: #(Point, Point),
  chain: List(Point),
) -> Result(List(Point), Nil) {
  let #(a, b) = seg
  let start = case list.first(chain) {
    Ok(point) -> point
    Error(_) -> Point(0.0, 0.0)
  }
  let end = last_point(chain)
  case near(a, end) {
    True -> Ok(list.append(chain, [b]))
    False ->
      case near(b, end) {
        True -> Ok(list.append(chain, [a]))
        False ->
          case near(b, start) {
            True -> Ok([a, ..chain])
            False ->
              case near(a, start) {
                True -> Ok([b, ..chain])
                False -> Error(Nil)
              }
          }
      }
  }
}

fn near(a: Point, b: Point) -> Bool {
  distance(a, b) <=. join_gap
}

fn last_point(points: List(Point)) -> Point {
  case list.reverse(points) |> list.first {
    Ok(point) -> point
    Error(_) -> Point(0.0, 0.0)
  }
}

fn path_length(points: List(Point)) -> Float {
  case points {
    [] | [_] -> 0.0
    [a, b, ..rest] -> distance(a, b) +. path_length([b, ..rest])
  }
}

fn segment(path: Path) -> Result(#(Point, Point), Nil) {
  case path.shape {
    Line(a, b) ->
      case distance(a, b) >. 1.0 {
        True -> Ok(#(a, b))
        False -> Error(Nil)
      }
  }
}

// Pick a high start and the downhill run that ends at the flag. The track is
// only that run, so it does not continue past the finish, and the start is not
// placed next to the lowest point.
fn choose_course(
  points: List(Point),
) -> #(List(Point), List(Float), Float, Point) {
  let bottom =
    list.fold(points, -1.0e9, fn(lowest, point) { float.max(lowest, point.y) })
  let top =
    list.fold(points, 1.0e9, fn(highest, point) { float.min(highest, point.y) })
  let margin = float.max(40.0, { bottom -. top } *. 0.22)
  let indexed = index_points(points)
  let high =
    list.filter(indexed, fn(item) {
      let #(_, point) = item
      point.y <. bottom -. margin
    })
  let pool = case high {
    [] -> indexed
    _ -> high
  }
  let #(course, _) =
    list.fold(pool, #([], -1.0e12), fn(best, item) {
      let #(index, _) = item
      let best = better(best, travel_from(points, index, False))
      better(best, travel_from(points, index, True))
    })
  let course = case list.length(course) >= 2 {
    True -> course
    False -> points
  }
  let lengths = segment_lengths(course)
  let total = list.fold(lengths, 0.0, fn(sum, len) { sum +. len })
  #(course, lengths, total, last_point(course))
}

fn index_points(points: List(Point)) -> List(#(Int, Point)) {
  let #(_, indexed) =
    list.fold(points, #(0, []), fn(state, point) {
      let #(index, acc) = state
      #(index + 1, [#(index, point), ..acc])
    })
  list.reverse(indexed)
}

fn travel_from(
  points: List(Point),
  index: Int,
  reverse: Bool,
) -> List(Point) {
  let oriented = case reverse {
    True -> list.reverse(points)
    False -> points
  }
  let start = case reverse {
    True -> list.length(points) - 1 - index
    False -> index
  }
  let tail = list.drop(oriented, start)
  list.take(tail, last_reachable_index(tail) + 1)
}

fn better(
  best: #(List(Point), Float),
  course: List(Point),
) -> #(List(Point), Float) {
  let score = course_score(course)
  let #(_, best_score) = best
  case score >. best_score {
    True -> #(course, score)
    False -> best
  }
}

// A real descent outranks a flat or uphill scrap. Length breaks ties.
fn course_score(course: List(Point)) -> Float {
  case course {
    [start, _, ..] -> {
      let finish = last_point(course)
      let drop = finish.y -. start.y
      case drop >. 8.0 {
        True -> drop *. 1000.0 +. path_length(course)
        False -> path_length(course) -. 100000.0
      }
    }
    _ -> -1.0e12
  }
}

fn last_reachable_index(points: List(Point)) -> Int {
  case points {
    [a, b, ..rest] ->
      case can_travel_forward(a, b) {
        True -> 1 + last_reachable_index([b, ..rest])
        False -> 0
      }
    _ -> 0
  }
}

fn can_travel_forward(a: Point, b: Point) -> Bool {
  let len = distance(a, b)
  case len <. 0.5 {
    True -> True
    False -> {
      let ty = { b.y -. a.y } /. len
      case ty >=. -0.02 {
        True -> True
        False -> {
          let sine = float.min(1.0, 0.0 -. ty)
          let cosine =
            float.square_root(float.max(0.0, 1.0 -. sine *. sine))
            |> result.unwrap(0.0)
          let needed =
            mass
            *. gravity
            *. sine
            +. mu_kinetic
            *. mass
            *. gravity
            *. cosine
          control_budget >. needed
        }
      }
    }
  }
}

// Spikes along the fall line between the start and the flag. Each height is
// random and capped, and the hit window is capped too, so one spike cannot
// cover the hill.
fn place_obstacles(
  lengths: List(Float),
  points: List(Point),
  total: Float,
  start_arc: Float,
  finish_arc: Float,
) -> List(Obstacle) {
  let travel = float.absolute_value(finish_arc -. start_arc)
  let pad = float.min(36.0, travel *. 0.16)
  let lo = float.min(start_arc, finish_arc) +. pad
  let hi = float.max(start_arc, finish_arc) -. pad *. 0.7
  let span = hi -. lo
  case travel <. 48.0 || span <. 12.0 {
    True -> []
    False -> {
      let count = int.clamp(float.round(travel /. 150.0), 1, 5)
      spike_slots(lengths, points, total, count, 0, lo, hi, [])
    }
  }
}

fn spike_slots(
  lengths: List(Float),
  points: List(Point),
  total: Float,
  count: Int,
  index: Int,
  lo: Float,
  hi: Float,
  acc: List(Obstacle),
) -> List(Obstacle) {
  case index >= count {
    True -> acc
    False -> {
      let band = { hi -. lo } /. int.to_float(count)
      let left = lo +. band *. int.to_float(index)
      let arc =
        float.clamp(
          left +. band *. { 0.25 +. float.random() *. 0.5 },
          0.0,
          total,
        )
      let size = spike_min +. float.random() *. { spike_max -. spike_min }
      let obstacle = make_obstacle(lengths, points, arc, size)
      spike_slots(lengths, points, total, count, index + 1, lo, hi, [
        obstacle,
        ..acc
      ])
    }
  }
}

fn make_obstacle(
  lengths: List(Float),
  points: List(Point),
  arc: Float,
  size: Float,
) -> Obstacle {
  let #(position, tangent) = locate(lengths, points, arc)
  let up = upward(tangent)
  let height = float.clamp(size, spike_min, spike_max)
  let half = float.clamp(size *. 0.28, 3.5, 7.0)
  Obstacle(
    arc: arc,
    size: height,
    left: Point(
      position.x -. tangent.x *. half +. up.x *. 2.0,
      position.y -. tangent.y *. half +. up.y *. 2.0,
    ),
    right: Point(
      position.x +. tangent.x *. half +. up.x *. 2.0,
      position.y +. tangent.y *. half +. up.y *. 2.0,
    ),
    tip: Point(position.x +. up.x *. height, position.y +. up.y *. height),
    cleared: False,
    cooling: False,
  )
}

// A fast pass bounces off. A slow pass clears the spike. Cooling stops the
// same spike from firing again until the skier has backed away.
fn hazards(
  obstacles: List(Obstacle),
  from: Float,
  to: Float,
  speed: Float,
  total: Float,
  height: Float,
) -> #(List(Obstacle), Float, Float) {
  let obstacles = list.map(obstacles, fn(obstacle) { cool_off(obstacle, to) })
  case from == to {
    True -> #(obstacles, speed, to)
    False ->
      case first_spike(obstacles, from, to) {
        Error(_) -> #(obstacles, speed, to)
        Ok(obstacle) ->
          case height >. obstacle.size {
            True -> #(clear_spike(obstacles, obstacle.arc), speed, to)
            False ->
              case float.absolute_value(speed) <=. safe_speed(obstacle.size) {
                True -> #(clear_spike(obstacles, obstacle.arc), speed, to)
                False -> {
                  let radius = hit_radius(obstacle.size)
                  let back = obstacle.arc -. sign_of(speed) *. { radius +. 1.5 }
                  #(
                    set_spike(obstacles, obstacle.arc, fn(spike) {
                      Obstacle(..spike, cooling: True)
                    }),
                    0.0 -. speed *. 0.45,
                    float.clamp(back, 0.0, total),
                  )
                }
              }
          }
      }
  }
}

fn clear_spike(obstacles: List(Obstacle), arc: Float) -> List(Obstacle) {
  set_spike(obstacles, arc, fn(spike) {
    Obstacle(..spike, cleared: True, cooling: False)
  })
}

fn cool_off(obstacle: Obstacle, arc: Float) -> Obstacle {
  case
    obstacle.cooling
    && float.absolute_value(arc -. obstacle.arc) >. hit_radius(obstacle.size)
  {
    True -> Obstacle(..obstacle, cooling: False)
    False -> obstacle
  }
}

fn first_spike(
  obstacles: List(Obstacle),
  from: Float,
  to: Float,
) -> Result(Obstacle, Nil) {
  let start: Result(Obstacle, Nil) = Error(Nil)
  list.fold(obstacles, start, fn(best, obstacle) {
    let in_the_way = case obstacle.cleared {
      True -> False
      False ->
        case obstacle.cooling && inside(obstacle, from) {
          True -> False
          False -> overlaps(from, to, obstacle)
        }
    }
    case in_the_way {
      False -> best
      True ->
        case best {
          Error(_) -> Ok(obstacle)
          Ok(prev) ->
            case
              float.absolute_value(obstacle.arc -. from)
              <. float.absolute_value(prev.arc -. from)
            {
              True -> Ok(obstacle)
              False -> Ok(prev)
            }
        }
    }
  })
}

fn inside(obstacle: Obstacle, arc: Float) -> Bool {
  float.absolute_value(arc -. obstacle.arc) <=. hit_radius(obstacle.size)
}

fn overlaps(from: Float, to: Float, obstacle: Obstacle) -> Bool {
  let lo = float.min(from, to)
  let hi = float.max(from, to)
  let nearest = float.clamp(obstacle.arc, lo, hi)
  float.absolute_value(obstacle.arc -. nearest) <=. hit_radius(obstacle.size)
}

fn set_spike(
  obstacles: List(Obstacle),
  arc: Float,
  change: fn(Obstacle) -> Obstacle,
) -> List(Obstacle) {
  list.map(obstacles, fn(obstacle) {
    case float.absolute_value(obstacle.arc -. arc) <. 0.05 {
      True -> change(obstacle)
      False -> obstacle
    }
  })
}

/// Bigger spikes must be taken more slowly. Even the smallest stays under the
/// speed of an unbraked run, and none asks for less than a slow snowplough.
fn safe_speed(size: Float) -> Float {
  float.clamp(10.4 -. size *. 0.38, 3.5, 8.0)
}

fn hit_radius(size: Float) -> Float {
  float.clamp(3.5 +. size *. 0.2, 4.0, 8.0)
}

fn upward(tangent: Vec) -> Vec {
  let left = Vec(0.0 -. tangent.y, tangent.x)
  let right = Vec(tangent.y, 0.0 -. tangent.x)
  case left.y <=. right.y {
    True -> left
    False -> right
  }
}

// ── Geometry ──────────────────────────────────────────────────────────────────

fn segment_lengths(points: List(Point)) -> List(Float) {
  case points {
    [] | [_] -> []
    [a, b, ..rest] -> [distance(a, b), ..segment_lengths([b, ..rest])]
  }
}

fn locate(
  lengths: List(Float),
  points: List(Point),
  arc: Float,
) -> #(Point, Vec) {
  case lengths, points {
    [len, ..ls], [a, b, ..rest] -> {
      let last = case ls {
        [] -> True
        _ -> False
      }
      case arc <=. len || last {
        True -> {
          let t = case len <=. 0.0001 {
            True -> 0.0
            False -> float.clamp(arc /. len, 0.0, 1.0)
          }
          #(
            Point(a.x +. { b.x -. a.x } *. t, a.y +. { b.y -. a.y } *. t),
            unit(b.x -. a.x, b.y -. a.y),
          )
        }
        False -> locate(ls, [b, ..rest], arc -. len)
      }
    }
    _, [a, ..] -> #(a, Vec(1.0, 0.0))
    _, _ -> #(Point(0.0, 0.0), Vec(1.0, 0.0))
  }
}

fn distance(a: Point, b: Point) -> Float {
  let dx = a.x -. b.x
  let dy = a.y -. b.y
  float.square_root(dx *. dx +. dy *. dy)
  |> result.unwrap(0.0)
}

fn add(a: Vec, b: Vec) -> Vec {
  Vec(a.x +. b.x, a.y +. b.y)
}

fn sub(a: Vec, b: Vec) -> Vec {
  Vec(a.x -. b.x, a.y -. b.y)
}

fn scale(v: Vec, k: Float) -> Vec {
  Vec(v.x *. k, v.y *. k)
}

fn dot(a: Vec, b: Vec) -> Float {
  a.x *. b.x +. a.y *. b.y
}

fn unit(x: Float, y: Float) -> Vec {
  let len =
    float.square_root(x *. x +. y *. y)
    |> result.unwrap(0.0)
  case len <. 0.0001 {
    True -> Vec(1.0, 0.0)
    False -> Vec(x /. len, y /. len)
  }
}

fn sign_of(x: Float) -> Float {
  case x <. 0.0 {
    True -> -1.0
    False ->
      case x >. 0.0 {
        True -> 1.0
        False -> 0.0
      }
  }
}

// ── Frames and keys ───────────────────────────────────────────────────────────

@external(javascript, "./ski_ffi.mjs", "installKeys")
fn do_install(
  on_down: fn(String) -> Nil,
  on_up: fn(String) -> Nil,
  on_jump: fn() -> Nil,
) -> Nil

@external(javascript, "./ski_ffi.mjs", "startLoop")
fn do_start(on_frame: fn(Float) -> Nil) -> Nil

@external(javascript, "./ski_ffi.mjs", "stopLoop")
fn do_stop() -> Nil

@external(javascript, "./ski_ffi.mjs", "blurActive")
fn do_blur() -> Nil

/// Drop keyboard focus so Space jumps instead of clicking the Ski button again.
pub fn release_focus() -> Effect(msg) {
  effect.from(fn(_) { do_blur() })
}

/// Listen for WASD and Space. Typing in the editor is ignored. Installed once.
pub fn install_keys(
  on_down: fn(String) -> msg,
  on_up: fn(String) -> msg,
  on_jump: fn() -> msg,
) -> Effect(msg) {
  effect.from(fn(dispatch) {
    do_install(fn(key) { dispatch(on_down(key)) }, fn(key) {
      dispatch(on_up(key))
    }, fn() { dispatch(on_jump()) })
  })
}

pub fn start_frames(on_frame: fn(Float) -> msg) -> Effect(msg) {
  effect.from(fn(dispatch) { do_start(fn(dt) { dispatch(on_frame(dt)) }) })
}

pub fn stop_frames() -> Effect(msg) {
  effect.from(fn(_) { do_stop() })
}
