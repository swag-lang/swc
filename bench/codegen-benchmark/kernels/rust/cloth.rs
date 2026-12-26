const W: usize = 96;
const H: usize = 96;
#[derive(Clone, Copy, Default)]
struct Vec3 { x: f32, y: f32, z: f32 }
#[derive(Clone, Copy, Default)]
struct Knot { at: Vec3, old: Vec3, weight: f32 }
struct Link { a: u32, b: u32, length: f32 }
fn main() {
  let mut knots = vec![Knot::default(); W * H]; let mut links: Vec<Link> = Vec::new();
  for y in 0..H { for x in 0..W {
    let k = &mut knots[y * W + x];
    k.at = Vec3 { x: x as f32 * 0.1, y: 0.0, z: y as f32 * 0.1 }; k.old = k.at;
    k.weight = if y == 0 && x % 8 == 0 { 0.0 } else { 1.0 };
    let mut join = |a: usize, b: usize, length: f32| links.push(Link { a: a as u32, b: b as u32, length });
    if x > 0 { join(y * W + x - 1, y * W + x, 0.1); }
    if y > 0 { join(y * W - W + x, y * W + x, 0.1); }
    if x > 0 && y > 0 { join(y * W - W + x - 1, y * W + x, 0.14142136); join(y * W - W + x, y * W + x - 1, 0.14142136); }
  } }
  for _ in 0..100 {
    for k in knots.iter_mut() {
      if k.weight == 0.0 { continue; }
      let old = k.at;
      k.at.x += (k.at.x - k.old.x) * 0.99;
      k.at.y += (k.at.y - k.old.y) * 0.99 - 0.002;
      k.at.z += (k.at.z - k.old.z) * 0.99;
      k.old = old;
    }
    for _ in 0..8 { for link in &links {
      let (ia, ib) = (link.a as usize, link.b as usize);
      let (a, b) = (knots[ia], knots[ib]);
      let dx = b.at.x - a.at.x; let dy = b.at.y - a.at.y; let dz = b.at.z - a.at.z;
      let length = (dx * dx + dy * dy + dz * dz).sqrt(); let weight = a.weight + b.weight;
      if weight == 0.0 || length == 0.0 { continue; }
      let push = (length - link.length) / (length * weight); let pa = push * a.weight; let pb = push * b.weight;
      let p = &mut knots[ia].at; p.x += dx * pa; p.y += dy * pa; p.z += dz * pa;
      let p = &mut knots[ib].at; p.x -= dx * pb; p.y -= dy * pb; p.z -= dz * pb;
    } }
    for k in knots.iter_mut() {
      let p = &mut k.at;
      let dx = p.x - 4.8; let dy = p.y + 3.0; let dz = p.z - 4.0; let far = dx * dx + dy * dy + dz * dz;
      if far < 4.0 && k.weight > 0.0 {
        let scale = 2.0 / far.sqrt();
        p.x = 4.8 + dx * scale; p.y = -3.0 + dy * scale; p.z = 4.0 + dz * scale;
      }
    }
  }
  let low: f64 = knots.iter().map(|k| k.at.y as f64).sum();
  println!("{} {}", links.len(), (-low / (W * H) as f64 * 10.0 + 0.5) as i64);
}
