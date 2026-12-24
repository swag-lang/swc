const WIDTH: usize = 1920; const HEIGHT: usize = 1080;
#[derive(Clone, Copy)] struct Pixel { r: u8, g: u8, b: u8, a: u8 }
const WEIGHTS: [u32; 5] = [1, 4, 6, 4, 1];
fn clamp(v: isize, most: isize) -> isize { if v < 0 { 0 } else if v > most { most } else { v } }
// Five weights that add to 16, along `dx` or `dy`.
fn blur(to: &mut [Pixel], from: &[Pixel], width: isize, height: isize, dx: isize, dy: isize) {
  for y in 0..height { for x in 0..width {
    let (mut r, mut g, mut b, mut a) = (8u32, 8u32, 8u32, 8u32);
    for k in 0..5 { let p = from[(clamp(y + (k - 2) * dy, height - 1) * width + clamp(x + (k - 2) * dx, width - 1)) as usize]; let w = WEIGHTS[k as usize]; r += p.r as u32 * w; g += p.g as u32 * w; b += p.b as u32 * w; a += p.a as u32 * w; }
    to[(y * width + x) as usize] = Pixel { r: (r >> 4) as u8, g: (g >> 4) as u8, b: (b >> 4) as u8, a: (a >> 4) as u8 };
  } }
}
// Mixes `from` over `to` as a window over another one.
fn mix(to: &mut [Pixel], from: &[Pixel]) {
  for i in 0..to.len() {
    let f = from[i]; let t = &mut to[i]; let a = f.a as u32; let n = 255 - a;
    t.r = ((f.r as u32 * a + t.r as u32 * n + 127) / 255) as u8; t.g = ((f.g as u32 * a + t.g as u32 * n + 127) / 255) as u8;
    t.b = ((f.b as u32 * a + t.b as u32 * n + 127) / 255) as u8; t.a = (a + t.a as u32 * n / 255) as u8;
  }
}
fn main() {
  let mut image = vec![Pixel { r: 0, g: 0, b: 0, a: 0 }; WIDTH * HEIGHT]; let mut other = image.clone(); let mut s = 1u32;
  for i in 0..WIDTH * HEIGHT { s = s.wrapping_mul(1664525).wrapping_add(1013904223); image[i] = Pixel { r: (s >> 24) as u8, g: (s >> 16) as u8, b: (i >> 3) as u8, a: (i / WIDTH) as u8 }; }
  for _ in 0..6 { blur(&mut other, &image, WIDTH as isize, HEIGHT as isize, 1, 0); blur(&mut image, &other, WIDTH as isize, HEIGHT as isize, 0, 1); mix(&mut image, &other); }
  let mut h = 1469598103934665603u64; for p in &image { h = (h ^ (p.r as u32 | (p.g as u32) << 8 | (p.b as u32) << 16 | (p.a as u32) << 24) as u64).wrapping_mul(1099511628211); }
  println!("{}", h);
}
