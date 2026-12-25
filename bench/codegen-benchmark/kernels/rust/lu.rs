const N: usize = 1000;
fn next(seed: &mut u32) -> u32 { *seed = seed.wrapping_mul(1664525).wrapping_add(1013904223); *seed >> 8 }
fn main() {
  let mut m = vec![[0f64; N]; N]; let mut b = vec![0f64; N]; let mut x = vec![0f64; N]; let mut seed = 12345u32;
  for i in 0..N { for j in 0..N { m[i][j] = next(&mut seed) as f64 / 16777216.0 - 0.5; b[i] += m[i][j]; } }
  let mut h = 0u64;
  for k in 0..N {
    let mut p = k;
    for i in k + 1..N { if m[i][k].abs() > m[p][k].abs() { p = i; } }
    h = h.wrapping_mul(31).wrapping_add(p as u64);
    if p != k { let (top, rest) = m.split_at_mut(p); for j in k..N { std::mem::swap(&mut top[k][j], &mut rest[0][j]); } b.swap(k, p); }
    let (top, rest) = m.split_at_mut(k + 1); let pivot = &top[k];
    for i in k + 1..N { let row = &mut rest[i - k - 1]; let f = row[k] / pivot[k]; for j in k..N { row[j] -= f * pivot[j]; } b[i] -= f * b[k]; }
  }
  for i in (0..N).rev() { let mut s = b[i]; for j in i + 1..N { s -= m[i][j] * x[j]; } x[i] = s / m[i][i]; }
  println!("{} {}", h, x.iter().filter(|v| (**v - 1.0).abs() < 1e-6).count());
}
