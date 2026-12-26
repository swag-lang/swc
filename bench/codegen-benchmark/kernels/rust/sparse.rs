const N: usize = 60000;
const PER: usize = 8;
fn next(seed: &mut u32) -> u32 { *seed = seed.wrapping_mul(1664525).wrapping_add(1013904223); *seed >> 8 }
fn multiply(values: &[f64], columns: &[i32], starts: &[i32], out: &mut [f64], input: &[f64]) {
  for i in 0..N {
    let mut sum = 0.0;
    for k in starts[i] as usize..starts[i + 1] as usize { sum += values[k] * input[columns[k] as usize]; }
    out[i] = sum;
  }
}
fn dot(a: &[f64], b: &[f64]) -> f64 { let mut sum = 0.0; for i in 0..N { sum += a[i] * b[i]; } sum }
fn main() {
  let mut values = vec![0f64; N * (PER * 2 + 1)]; let mut columns = vec![0i32; N * (PER * 2 + 1)]; let mut starts = vec![0i32; N + 1];
  let mut x = vec![0f64; N]; let mut r = vec![0f64; N]; let mut p = vec![0f64; N]; let mut q = vec![0f64; N];
  let mut seed = 12345u32; let mut far = [0usize; PER]; let mut count = 0;
  for i in 0..PER { far[i] = 1 + i * 37 + (next(&mut seed) % 300) as usize * i; }
  for i in 0..N {
    starts[i] = count as i32;
    for k in (0..PER).rev() { if i >= far[k] { values[count] = -1.0 / (k + 1) as f64; columns[count] = (i - far[k]) as i32; count += 1; } }
    values[count] = 5.6; columns[count] = i as i32; count += 1;
    for k in 0..PER { if i + far[k] < N { values[count] = -1.0 / (k + 1) as f64; columns[count] = (i + far[k]) as i32; count += 1; } }
  }
  starts[N] = count as i32;
  let mut total = 0.0;
  for _ in 0..4 {
    for i in 0..N { x[i] = 0.0; r[i] = (next(&mut seed) % 1000) as f64 * 0.001; p[i] = r[i]; }
    let mut before = dot(&r, &r);
    for _ in 0..50 {
      multiply(&values, &columns, &starts, &mut q, &p);
      let a = before / dot(&p, &q);
      for i in 0..N { x[i] += a * p[i]; r[i] -= a * q[i]; }
      let after = dot(&r, &r); let b = after / before;
      for i in 0..N { p[i] = r[i] + b * p[i]; }
      before = after;
    }
    total += dot(&x, &x).sqrt();
  }
  println!("{} {}", count, (total * 100.0 + 0.5) as i64);
}
