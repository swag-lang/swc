const N: usize = 200000; const D: usize = 8; const K: usize = 16;
fn next(seed: &mut u32) -> u32 { *seed = seed.wrapping_mul(1664525).wrapping_add(1013904223); *seed >> 8 }
fn distance(a: &[f64; D], b: &[f64; D]) -> f64 { let mut s = 0.0; for i in 0..D { let d = a[i] - b[i]; s += d * d; } s }
fn main() {
  let mut seed = 12345u32; let mut points = vec![[0f64; D]; N]; let mut centers = [[0f64; D]; K]; let mut group = vec![0i32; N];
  for i in 0..N { let home = (next(&mut seed) % 23) as i64; for d in 0..D { points[i][d] = ((home * (d as i64 + 3)) % 29) as f64 * 8.0 + (next(&mut seed) % 1000) as f64 * 0.03125; } }
  for k in 0..K { for d in 0..D { centers[k][d] = points[k * 1000][d]; } }
  let (mut moved, mut rounds, mut total) = (0i64, 0, 0f64);
  while rounds < 30 {
    let mut counts = [0i64; K]; let mut sums = [[0f64; D]; K];
    let mut changes = 0; total = 0.0;
    for i in 0..N {
      let mut best = 0; let mut least = distance(&points[i], &centers[0]);
      for k in 1..K { let s = distance(&points[i], &centers[k]); if s < least { least = s; best = k; } }
      if group[i] != best as i32 { group[i] = best as i32; changes += 1; }
      counts[best] += 1; total += least;
      for d in 0..D { sums[best][d] += points[i][d]; }
    }
    for k in 0..K { if counts[k] != 0 { for d in 0..D { centers[k][d] = sums[k][d] / counts[k] as f64; } } }
    moved += changes;
    if changes == 0 { break; }
    rounds += 1;
  }
  let mut sum = 0u64; for i in 0..N { sum = sum.wrapping_mul(31).wrapping_add(group[i] as u64); }
  println!("{} {} {} {}", rounds, moved, (total / 1000.0) as i64, sum);
}
