const WIDTH: i32 = 800; const HEIGHT: i32 = 600; const BALLS: usize = 12;
#[derive(Clone, Copy)] struct V { x: f64, y: f64, z: f64 }
#[derive(Clone, Copy)] struct Ball { center: V, radius: f64, color: V, shine: f64 }
struct Hit { index: i32, t: f64 }
fn vec(x: f64, y: f64, z: f64) -> V { V { x, y, z } }
fn add(a: V, b: V) -> V { vec(a.x + b.x, a.y + b.y, a.z + b.z) }
fn sub(a: V, b: V) -> V { vec(a.x - b.x, a.y - b.y, a.z - b.z) }
fn scale(a: V, s: f64) -> V { vec(a.x * s, a.y * s, a.z * s) }
fn dot(a: V, b: V) -> f64 { a.x * b.x + a.y * b.y + a.z * b.z }
fn unit(a: V) -> V { scale(a, 1.0 / dot(a, a).sqrt()) }
fn trace(balls: &[Ball; BALLS], from: V, along: V) -> Hit {
  let mut hit = Hit { index: -1, t: 1e30 };
  for i in 0..BALLS {
    let ball = &balls[i]; let to = sub(ball.center, from); let b = dot(to, along); let d = b * b - dot(to, to) + ball.radius * ball.radius;
    if d < 0.0 { continue; }
    let root = d.sqrt(); let mut t = b - root; if t < 1e-4 { t = b + root; }
    if t >= 1e-4 && t < hit.t { hit.index = i as i32; hit.t = t; }
  }
  hit
}
fn shade(balls: &[Ball; BALLS], from: V, along: V, depth: i32) -> V {
  let hit = trace(balls, from, along);
  if hit.index < 0 { let k = 0.5 * (along.y + 1.0); return vec(1.0 - 0.5 * k, 1.0 - 0.3 * k, 1.0); }
  let ball = &balls[hit.index as usize]; let light = unit(vec(1.0, 2.0, -1.5));
  let place = add(from, scale(along, hit.t)); let normal = scale(sub(place, ball.center), 1.0 / ball.radius);
  let mut lit = dot(normal, light); if lit < 0.0 || trace(balls, place, light).index >= 0 { lit = 0.0; }
  let mut color = scale(ball.color, 0.1 + 0.9 * lit);
  if depth < 5 && ball.shine > 0.0 { let away = sub(along, scale(normal, 2.0 * dot(along, normal))); color = add(scale(color, 1.0 - ball.shine), scale(shade(balls, place, unit(away), depth + 1), ball.shine)); }
  color
}
fn level(c: f64) -> i64 { if c >= 1.0 { 255 } else { (c * 255.0) as i64 } }
fn main() {
  let mut balls = [Ball { center: vec(0.0, -1001.2, 4.0), radius: 1000.0, color: vec(0.7, 0.7, 0.6), shine: 0.2 }; BALLS];
  for i in 0..BALLS - 1 {
    balls[i] = Ball { center: vec((i % 4) as f64 * 1.5 - 2.2, (i / 4) as f64 * 1.2 - 0.6, 4.0 + (i % 3) as f64 * 1.1), radius: 0.6,
      color: vec(0.3 + 0.2 * (i % 4) as f64, 0.9 - 0.2 * (i % 3) as f64, 0.4 + 0.1 * (i % 5) as f64), shine: 0.15 * (i % 5) as f64 };
  }
  let mut sum = 0i64;
  for y in 0..HEIGHT { for x in 0..WIDTH { for s in 0..4 {
    let px = (x as f64 + (s & 1) as f64 * 0.5 - (WIDTH / 2) as f64) / HEIGHT as f64; let py = ((HEIGHT / 2 - y) as f64 - (s >> 1) as f64 * 0.5) / HEIGHT as f64;
    let c = shade(&balls, vec(0.0, 0.3, -2.0), unit(vec(px, py, 1.0)), 0); sum += level(c.x) + level(c.y) + level(c.z);
  } } }
  println!("{:.0}", 10000.0 * sum as f64 / (WIDTH * HEIGHT * 12) as f64);
}
