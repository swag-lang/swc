const N: usize = 24000000;
static LETTERS: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
fn next(seed: &mut u32) -> u32 { *seed = seed.wrapping_mul(1664525).wrapping_add(1013904223); *seed >> 8 }
fn encode(from: &[u8], to: &mut [u8]) -> usize {
  let (mut at, mut i) = (0, 0);
  while i + 2 < from.len() {
    let v = (from[i] as u32) << 16 | (from[i + 1] as u32) << 8 | from[i + 2] as u32;
    to[at] = LETTERS[(v >> 18) as usize]; to[at + 1] = LETTERS[(v >> 12 & 63) as usize]; to[at + 2] = LETTERS[(v >> 6 & 63) as usize]; to[at + 3] = LETTERS[(v & 63) as usize];
    at += 4; i += 3;
  }
  at
}
fn decode(values: &[u8; 256], from: &[u8], to: &mut [u8]) -> i64 {
  let (mut at, mut i) = (0, 0);
  while i + 3 < from.len() {
    let (a, b, c, d) = (values[from[i] as usize], values[from[i + 1] as usize], values[from[i + 2] as usize], values[from[i + 3] as usize]);
    if (a | b | c | d) & 0x80 != 0 { return -1; }
    let v = (a as u32) << 18 | (b as u32) << 12 | (c as u32) << 6 | d as u32;
    to[at] = (v >> 16) as u8; to[at + 1] = (v >> 8) as u8; to[at + 2] = v as u8;
    at += 3; i += 4;
  }
  at as i64
}
fn main() {
  let mut seed = 12345u32; let mut values = [255u8; 256];
  for i in 0..64 { values[LETTERS[i] as usize] = i as u8; }
  let mut data = vec![0u8; N]; let mut back = vec![0u8; N]; let mut text = vec![0u8; N / 3 * 4];
  for i in 0..N { data[i] = next(&mut seed) as u8; }
  let (mut size, mut done, mut sum) = (0, 0, 0u64);
  for round in 0..8 {
    size = encode(&data, &mut text); done = decode(&values, &text, &mut back);
    for i in 0..done as usize { sum += (back[i] == data[i]) as u64; }
    sum = sum * 3 + text[round * 1000] as u64; data[round] ^= 1;
  }
  println!("{} {} {}", size, done, sum);
}
