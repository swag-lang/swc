const N: usize = 14000;
fn next(seed: &mut u32) -> u32 { *seed = seed.wrapping_mul(1664525).wrapping_add(1013904223); *seed >> 8 }
fn main() {
  let mut a = vec![0u8; N]; let mut b = vec![0u8; N]; let mut row = vec![0u32; N + 1]; let mut seed = 12345u32;
  for i in 0..N { a[i] = (next(&mut seed) >> 5 & 3) as u8; }
  let mut k = 0;
  for i in 0..N { let v = next(&mut seed) >> 5 & 31; b[i] = if v < 4 { v as u8 } else { a[k % N] }; k += if v == 4 { 2 } else if v == 5 { 0 } else { 1 }; }
  for j in 0..=N { row[j] = j as u32; }
  let mut sum = 0u64;
  for i in 1..=N {
    let mut corner = row[0]; row[0] = i as u32;
    for j in 1..=N { let up = row[j]; let change = corner + (a[i - 1] != b[j - 1]) as u32; row[j] = change.min(up.min(row[j - 1]) + 1); corner = up; }
    sum += row[N] as u64;
  }
  println!("{} {}", row[N], sum);
}
