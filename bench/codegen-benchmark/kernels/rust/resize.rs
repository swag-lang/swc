const W: usize = 640;
const H: usize = 480;
fn main() {
  let mut from = vec![0u8; W * H * 4]; let mut to = vec![0u8; 1280 * 960 * 4]; let mut seed = 12345u32; let mut sum = 0u32;
  for i in 0..from.len() { seed = seed.wrapping_mul(1664525).wrapping_add(1013904223); from[i] = ((i >> 4) as u32).wrapping_add(seed >> 28) as u8; }
  for turn in 0..16 {
    let w = 800 + turn * 32; let h = 600 + turn * 24;
    for y in 0..h {
      let fy = y * ((H - 1) << 8) / h; let wy = (fy & 255) as i32;
      let a = &from[(fy >> 8) * W * 4..]; let b = &a[W * 4..];
      let step = ((W - 1) << 16) / w; let mut fx = 0;
      for out in to[y * w * 4..(y + 1) * w * 4].chunks_exact_mut(4) {
        let x0 = (fx >> 16) * 4; let wx = ((fx >> 8) & 255) as i32;
        let (a, b) = (&a[x0..x0 + 8], &b[x0..x0 + 8]);
        for c in 0..4 {
          let top = a[c] as i32 * (256 - wx) + a[4 + c] as i32 * wx;
          let low = b[c] as i32 * (256 - wx) + b[4 + c] as i32 * wx;
          out[c] = ((top * (256 - wy) + low * wy + 32768) >> 16) as u8;
        }
        fx += step;
      }
    }
    for i in (0..w * h * 4).step_by(997) { sum = sum.wrapping_mul(31).wrapping_add(to[i] as u32); }
  }
  println!("{}", sum);
}
