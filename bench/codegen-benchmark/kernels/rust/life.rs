const W: usize = 1024;
const H: usize = 768;
fn next(seed: &mut u32) -> u32 { *seed = seed.wrapping_mul(1664525).wrapping_add(1013904223); *seed >> 8 }
fn turn(from: &[[u8; W + 2]], to: &mut [[u8; W + 2]]) {
  for y in 1..=H { let (a, b, c, out) = (&from[y - 1], &from[y], &from[y + 1], &mut to[y]);
    for x in 1..=W { let n = a[x - 1] + a[x] + a[x + 1] + b[x - 1] + b[x + 1] + c[x - 1] + c[x] + c[x + 1]; out[x] = (n == 3 || (n == 2 && b[x] != 0)) as u8; } }
}
fn main() {
  let mut one = vec![[0u8; W + 2]; H + 2]; let mut two = one.clone(); let mut seed = 12345u32;
  for y in 1..=H { for x in 1..=W { one[y][x] = (next(&mut seed) >> 5 & 1) as u8; } }
  for _ in 0..100 { turn(&one, &mut two); turn(&two, &mut one); }
  let (mut count, mut h) = (0i64, 2166136261u32);
  for y in 1..=H { for x in 1..=W { count += one[y][x] as i64; h = (h ^ one[y][x] as u32).wrapping_mul(16777619); } }
  println!("{} {}", count, h);
}
