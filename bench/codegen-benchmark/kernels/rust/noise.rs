const W: usize = 1024; const H: usize = 1024;
fn next(seed: &mut u32) -> u32 { *seed = seed.wrapping_mul(1664525).wrapping_add(1013904223); *seed >> 8 }
fn fade(t: f32) -> f32 { t * t * t * (t * (t * 6.0 - 15.0) + 10.0) }
fn mix(a: f32, b: f32, t: f32) -> f32 { a + t * (b - a) }
fn slope(hash: u8, x: f32, y: f32) -> f32 {
  let h = hash & 7;
  let (u, v) = if h < 4 { (x, y) } else { (y, x) };
  (if h & 1 != 0 { -u } else { u }) + (if h & 2 != 0 { -2.0 * v } else { 2.0 * v })
}
fn noise(order: &[u8; 512], x: f32, y: f32) -> f32 {
  let (fx, fy) = (x.floor(), y.floor());
  let (cx, cy) = ((fx as i32 & 255) as usize, (fy as i32 & 255) as usize);
  let (dx, dy) = (x - fx, y - fy); let (u, v) = (fade(dx), fade(dy));
  let a = order[cx] as usize + cy; let b = order[cx + 1] as usize + cy;
  mix(mix(slope(order[a], dx, dy), slope(order[b], dx - 1.0, dy), u),
      mix(slope(order[a + 1], dx, dy - 1.0), slope(order[b + 1], dx - 1.0, dy - 1.0), u), v)
}
fn main() {
  let mut seed = 12345u32; let mut order = [0u8; 512]; let mut height = vec![0f32; W * H];
  for i in 0..256 { order[i] = i as u8; }
  for i in (1..256).rev() { let k = (next(&mut seed) % (i as u32 + 1)) as usize; order.swap(i, k); }
  for i in 0..256 { order[i + 256] = order[i]; }
  for y in 0..H { for x in 0..W {
    let (mut sum, mut size, mut scale) = (0f32, 1f32, 0.0078125f32);
    for _ in 0..6 {
      sum += noise(&order, (x as i32 - 300) as f32 * scale + 0.37, (y as i32 - 500) as f32 * scale + 0.71) * size;
      size *= 0.5; scale *= 2.0;
    }
    height[y * W + x] = sum;
  } }
  let (mut total, mut high) = (0f64, 0i64);
  for i in 0..W * H { total += (height[i] * height[i]) as f64; if height[i] > 0.0 { high += 1; } }
  println!("{} {}", (total / 1000.0) as i64, high / 1000);
}
