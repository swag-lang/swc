const W: usize = 1024; const H: usize = 768;
#[derive(Clone, Copy)] struct Point { x: f32, y: f32, z: f32 }
struct Triangle { a: Point, b: Point, c: Point, color: u32 }
fn next(seed: &mut u32) -> u32 { *seed = seed.wrapping_mul(1664525).wrapping_add(1013904223); *seed >> 8 }
fn number(seed: &mut u32, limit: u32) -> f32 { (next(seed) % (limit * 16)) as i32 as f32 * 0.0625 }
fn edge(a: Point, b: Point, x: f32, y: f32) -> f32 { (b.x - a.x) * (y - a.y) - (b.y - a.y) * (x - a.x) }
fn least(a: f32, b: f32) -> f32 { if a < b { a } else { b } }
fn most(a: f32, b: f32) -> f32 { if a > b { a } else { b } }
fn draw(t: &Triangle, depth: &mut [f32], color: &mut [u32]) -> i64 {
  let (a, mut b, mut c) = (t.a, t.b, t.c);
  let mut area = edge(a, b, c.x, c.y);
  if area == 0.0 { return 0; }
  if area < 0.0 { std::mem::swap(&mut b, &mut c); area = -area; }
  let x0 = most(0.0, least(a.x, least(b.x, c.x))) as i32; let x1 = least((W - 1) as f32, most(a.x, most(b.x, c.x))) as i32;
  let y0 = most(0.0, least(a.y, least(b.y, c.y))) as i32; let y1 = least((H - 1) as f32, most(a.y, most(b.y, c.y))) as i32;
  let mut drawn = 0; let scale = 1.0 / area;
  for y in y0..y1 + 1 { for x in x0..x1 + 1 {
    let (px, py) = (x as f32 + 0.5, y as f32 + 0.5);
    let (u, v, w) = (edge(b, c, px, py), edge(c, a, px, py), edge(a, b, px, py));
    if u < 0.0 || v < 0.0 || w < 0.0 { continue; }
    let z = (u * a.z + v * b.z + w * c.z) * scale;
    let at = y as usize * W + x as usize;
    if z < depth[at] { depth[at] = z; color[at] = t.color.wrapping_add((u * scale * 63.0) as i32 as u32); drawn += 1; }
  } }
  drawn
}
fn main() {
  let mut seed = 12345u32; let mut depth = vec![0f32; W * H]; let mut color = vec![0u32; W * H];
  let (mut drawn, mut sum) = (0, 0u64);
  for _ in 0..6 {
    for i in 0..W * H { depth[i] = 1e9; color[i] = 0; }
    for _ in 0..6000 {
      let s = &mut seed; let size = 10 + next(s) % 90;
      let (x, y, z) = (number(s, W as u32), number(s, H as u32), number(s, 100));
      let (bx, by, bz) = (number(s, size), number(s, size), number(s, 10)); let (cx, cy, cz) = (number(s, size), number(s, size), number(s, 10));
      let t = Triangle { a: Point { x, y, z }, b: Point { x: x + bx, y: y + by, z: z + bz }, c: Point { x: x - cx, y: y + cy, z: z + cz }, color: next(s) & 0xC0C0C0 };
      drawn += draw(&t, &mut depth, &mut color);
    }
    for i in 0..W * H { sum = sum.wrapping_mul(31).wrapping_add(color[i] as u64); }
  }
  println!("{} {}", drawn, sum);
}
