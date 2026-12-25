const N: usize = 1048576;
#[derive(Clone, Copy)] struct Complex { re: f64, im: f64 }
fn next(seed: &mut u32) -> u32 { *seed = seed.wrapping_mul(1664525).wrapping_add(1013904223); *seed >> 8 }
fn mul(a: Complex, b: Complex) -> Complex { Complex { re: a.re * b.re - a.im * b.im, im: a.re * b.im + a.im * b.re } }
fn add(a: Complex, b: Complex) -> Complex { Complex { re: a.re + b.re, im: a.im + b.im } }
fn sub(a: Complex, b: Complex) -> Complex { Complex { re: a.re - b.re, im: a.im - b.im } }
fn find_turns(turns: &mut [Complex]) {
  let mut roots = vec![Complex { re: 0.0, im: 0.0 }; N / 2]; let mut root = Complex { re: 0.0, im: 1.0 }; turns[0] = Complex { re: 1.0, im: 0.0 };
  let mut m = N / 4; while m > 0 { roots[m] = root; let re = ((1.0 + root.re) / 2.0).sqrt(); root = Complex { re, im: root.im / (2.0 * re) }; m /= 2; }
  let mut m = 1; while m < N / 2 { for k in 0..m { turns[m + k] = mul(turns[k], roots[m]); } m *= 2; }
}
fn transform(data: &mut [Complex], turns: &[Complex], sign: f64) {
  let mut j = 0;
  for i in 1..N { let mut bit = N >> 1; while j & bit != 0 { j ^= bit; bit >>= 1; } j |= bit; if i < j { data.swap(i, j); } }
  let mut half = 1;
  while half < N {
    let step = N / 2 / half; let mut at = 0;
    while at < N {
      for k in 0..half {
        let mut w = turns[k * step]; w.im *= sign;
        let a = data[at + k]; let b = mul(data[at + k + half], w);
        data[at + k] = add(a, b); data[at + k + half] = sub(a, b);
      }
      at += 2 * half;
    }
    half *= 2;
  }
}
fn main() {
  let zero = Complex { re: 0.0, im: 0.0 }; let mut turns = vec![zero; N / 2]; let mut data = vec![zero; N]; let mut seed = 12345u32;
  find_turns(&mut turns);
  for d in data.iter_mut() { d.re = (next(&mut seed) % 256) as f64; d.im = (next(&mut seed) % 256) as f64; }
  transform(&mut data, &turns, 1.0);
  let (mut top, mut most) = (1, 0.0);
  for i in 1..N { let e = data[i].re * data[i].re + data[i].im * data[i].im; if e > most { most = e; top = i; } }
  transform(&mut data, &turns, -1.0);
  let mut right = 0; seed = 12345;
  for d in &data { right += ((d.re / N as f64 + 0.5) as i64 == (next(&mut seed) % 256) as i64) as i64; right += ((d.im / N as f64 + 0.5) as i64 == (next(&mut seed) % 256) as i64) as i64; }
  println!("{} {}", top, right);
}
