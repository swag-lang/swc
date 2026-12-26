const N: usize = 2000000;
fn next(seed: &mut u32) -> u32 { *seed = seed.wrapping_mul(1664525).wrapping_add(1013904223); *seed >> 8 }
fn put(packed: &mut [u8], mut at: usize, mut x: u64) -> usize {
  while x >= 128 { packed[at] = (x | 128) as u8; at += 1; x >>= 7; }
  packed[at] = x as u8; at + 1
}
fn get(packed: &[u8], mut at: usize) -> (usize, u64) {
  let mut value = 0u64; let mut shift = 0;
  while packed[at] & 128 != 0 { value |= ((packed[at] & 127) as u64) << shift; at += 1; shift += 7; }
  (at + 1, value | (packed[at] as u64) << shift)
}
fn main() {
  let mut seed = 12345u32; let mut packed = vec![0u8; N * 10];
  let mut values: Vec<u64> = (0..N).map(|_| { let x = (next(&mut seed) as u64) << 24 | next(&mut seed) as u64; x >> (next(&mut seed) % 48) }).collect();
  let mut sum = 0u64; let mut size = 0;
  for round in 0..10 {
    let mut end = 0; let mut last = 0i64;
    for &value in &values {
      let d = value as i64 - last; last = value as i64;
      end = put(&mut packed, end, (d as u64) << 1 ^ (d >> 63) as u64);
    }
    size += end; last = 0;
    let mut at = 0;
    while at < end {
      let (after, x) = get(&packed, at); at = after;
      last += (x >> 1 ^ (x & 1).wrapping_neg()) as i64; sum = sum.wrapping_mul(31).wrapping_add(last as u64);
    }
    values[round * 1000] ^= 0xFFFF;
  }
  println!("{} {}", size, sum);
}
