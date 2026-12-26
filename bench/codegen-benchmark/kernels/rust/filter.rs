const N: usize = 6000000; const BANDS: usize = 4;
#[derive(Clone, Copy)] struct Band { b0: f32, b1: f32, b2: f32, a1: f32, a2: f32 }
#[derive(Clone, Copy)] struct State { x: f32, y: f32 }
fn next(seed: &mut u32) -> u32 { *seed = seed.wrapping_mul(1664525).wrapping_add(1013904223); *seed >> 8 }
fn band_of(at: f32, width: f32, gain: f32) -> Band {
  let w = 6.2831853f32 * at / 48000.0; let s = w.sin() / (2.0 * width); let a = 10f32.powf(gain / 40.0); let d = 1.0 + s / a;
  Band { b0: (1.0 + s * a) / d, b1: -2.0 * w.cos() / d, b2: (1.0 - s * a) / d, a1: -2.0 * w.cos() / d, a2: (1.0 - s / a) / d }
}
fn limit(v: f32) -> f32 { if v < -1.0 { -1.0 } else if v > 1.0 { 1.0 } else { v } }
fn main() {
  let mut input = vec![0i16; N * 2]; let mut out = vec![0i16; N * 2]; let mut seed = 12345u32; let mut level = 0i32;
  for v in input.iter_mut() { level += (next(&mut seed) % 4001) as i32 - 2000 - level / 16; *v = level as i16; }
  let bands = [band_of(90.0, 0.8, 5.0), band_of(700.0, 1.2, -4.0), band_of(2500.0, 0.9, 3.0), band_of(9000.0, 0.7, 6.0)];
  let mut states = [[State { x: 0.0, y: 0.0 }; BANDS]; 2];
  for i in 0..N {
    for c in 0..2 {
      let mut v = input[i * 2 + c] as f32 / 32768.0;
      for k in 0..BANDS {
        let b = &bands[k]; let s = &mut states[c][k];
        let y = b.b0 * v + s.x;
        s.x = b.b1 * v - b.a1 * y + s.y;
        s.y = b.b2 * v - b.a2 * y;
        v = y;
      }
      v = limit(v * 1.5);
      out[i * 2 + c] = ((v - v * v * v / 3.0) * 32767.0) as i16;
    }
  }
  let mut loud = 0i64; let mut energy = 0f64;
  for &o in &out { let v = o as f64 / 32768.0; energy += v * v; loud += (o > 12000 || o < -12000) as i64; }
  println!("{} {:.0}", loud / 1000, energy / 1000.0);
}
