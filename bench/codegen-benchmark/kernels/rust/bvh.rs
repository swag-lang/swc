const BALLS: usize = 20000; const RAYS: usize = 250000;
#[derive(Clone, Copy, Default)] struct V { x: f32, y: f32, z: f32 }
#[derive(Clone, Copy, Default)] struct Ball { center: V, radius: f32 }
#[derive(Clone, Copy, Default)] struct Node { low: V, high: V, left: i32, first: i32, count: i32 }
fn next(seed: &mut u32) -> u32 { *seed = seed.wrapping_mul(1664525).wrapping_add(1013904223); *seed >> 8 }
fn number(seed: &mut u32, limit: u32) -> f32 { (next(seed) % (limit * 16)) as i32 as f32 * 0.0625 }
fn least(a: f32, b: f32) -> f32 { if a < b { a } else { b } }
fn most(a: f32, b: f32) -> f32 { if a > b { a } else { b } }
fn along(v: V, axis: i32) -> f32 { if axis == 0 { v.x } else if axis == 1 { v.y } else { v.z } }
fn build(balls: &mut [Ball], nodes: &mut [Node], made: &mut i32, at: i32, first: i32, count: i32) {
  let (mut low, mut high) = (V { x: 1e9, y: 1e9, z: 1e9 }, V { x: -1e9, y: -1e9, z: -1e9 });
  for b in &balls[first as usize..(first + count) as usize] {
    low.x = least(low.x, b.center.x - b.radius); high.x = most(high.x, b.center.x + b.radius);
    low.y = least(low.y, b.center.y - b.radius); high.y = most(high.y, b.center.y + b.radius);
    low.z = least(low.z, b.center.z - b.radius); high.z = most(high.z, b.center.z + b.radius);
  }
  nodes[at as usize] = Node { low, high, left: 0, first, count };
  if count <= 4 { return; }
  let (x, y, z) = (high.x - low.x, high.y - low.y, high.z - low.z);
  let axis = if x > y { if x > z { 0 } else { 2 } } else if y > z { 1 } else { 2 };
  let middle = first + count / 2; let (mut from, mut to) = (first, first + count - 1);
  while from < to {
    let pivot = along(balls[((from + to) / 2) as usize].center, axis); let (mut i, mut k) = (from, to);
    while i <= k {
      while along(balls[i as usize].center, axis) < pivot { i += 1; }
      while along(balls[k as usize].center, axis) > pivot { k -= 1; }
      if i <= k { balls.swap(i as usize, k as usize); i += 1; k -= 1; }
    }
    if middle <= k { to = k; } else if middle >= i { from = i; } else { break; }
  }
  let left = *made; *made += 2; nodes[at as usize].left = left;
  build(balls, nodes, made, left, first, middle - first); build(balls, nodes, made, left + 1, middle, first + count - middle);
}
fn enter(n: &Node, from: V, inverse: V, limit: f32) -> f32 {
  let (x0, x1) = ((n.low.x - from.x) * inverse.x, (n.high.x - from.x) * inverse.x);
  let (y0, y1) = ((n.low.y - from.y) * inverse.y, (n.high.y - from.y) * inverse.y);
  let (z0, z1) = ((n.low.z - from.z) * inverse.z, (n.high.z - from.z) * inverse.z);
  let near = most(most(least(x0, x1), least(y0, y1)), most(least(z0, z1), 0.0));
  let far = least(least(most(x0, x1), most(y0, y1)), least(most(z0, z1), limit));
  if near <= far { near } else { 1e30 }
}
fn trace(balls: &[Ball], nodes: &[Node], from: V, way: V) -> f32 {
  let inverse = V { x: 1.0 / way.x, y: 1.0 / way.y, z: 1.0 / way.z };
  let mut stack = [0i32; 64]; let (mut top, mut found, mut at) = (0usize, 1e30f32, 0i32);
  if enter(&nodes[0], from, inverse, found) == 1e30 { return found; }
  loop {
    let n = &nodes[at as usize];
    if n.left == 0 {
      for s in &balls[n.first as usize..(n.first + n.count) as usize] {
        let d = V { x: s.center.x - from.x, y: s.center.y - from.y, z: s.center.z - from.z };
        let b = d.x * way.x + d.y * way.y + d.z * way.z;
        let r = b * b - (d.x * d.x + d.y * d.y + d.z * d.z) + s.radius * s.radius;
        if r < 0.0 { continue; }
        let t = b - r.sqrt();
        if t > 0.0 && t < found { found = t; }
      }
    } else {
      let (mut a, mut b) = (n.left, n.left + 1);
      let (mut da, mut db) = (enter(&nodes[a as usize], from, inverse, found), enter(&nodes[b as usize], from, inverse, found));
      if db < da { std::mem::swap(&mut a, &mut b); std::mem::swap(&mut da, &mut db); }
      if da != 1e30 { if db != 1e30 { stack[top] = b; top += 1; } at = a; continue; }
    }
    if top == 0 { return found; }
    top -= 1; at = stack[top];
  }
}
fn main() {
  let mut seed = 12345u32; let s = &mut seed;
  let mut balls = vec![Ball::default(); BALLS]; let mut nodes = vec![Node::default(); BALLS * 2];
  for i in 0..BALLS { let (x, y, z) = (number(s, 1000), number(s, 1000), number(s, 1000)); balls[i] = Ball { center: V { x, y, z }, radius: number(s, 8) + 1.0 }; }
  let mut made = 1; build(&mut balls, &mut nodes, &mut made, 0, 0, BALLS as i32);
  let (mut hits, mut total) = (0i64, 0f64);
  for _ in 0..RAYS {
    let (x, y, dx, dy, dz) = (number(s, 1000), number(s, 1000), number(s, 200) - 100.0, number(s, 200) - 100.0, 200f32);
    let size = 1.0 / (dx * dx + dy * dy + dz * dz).sqrt();
    let t = trace(&balls, &nodes, V { x, y, z: -10.0 }, V { x: dx * size + 1e-6, y: dy * size + 1e-6, z: dz * size });
    if t != 1e30 { hits += 1; total += t as f64; }
  }
  println!("{} {} {}", made, hits / 1000, (total / 1000000.0) as i64);
}
