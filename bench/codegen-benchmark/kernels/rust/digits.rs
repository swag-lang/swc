const N: usize = 1000000;
fn next(seed: &mut u32) -> u32 { *seed = seed.wrapping_mul(1664525).wrapping_add(1013904223); *seed >> 8 }
static PAIRS: &[u8; 200] = b"00010203040506070809101112131415161718192021222324252627282930313233343536373839404142434445464748495051525354555657585960616263646566676869707172737475767778798081828384858687888990919293949596979899";
fn put(text: &mut [u8], at: usize, mut x: u64) -> usize {
  let mut n = 1; let mut y = x;
  while y >= 10 { y /= 10; n += 1; }
  let end = at + n; let mut q = end;
  while x >= 100 { let two = (x % 100) as usize * 2; x /= 100; q -= 2; text[q + 1] = PAIRS[two + 1]; text[q] = PAIRS[two]; }
  if x >= 10 { let two = x as usize * 2; text[q - 1] = PAIRS[two + 1]; text[q - 2] = PAIRS[two]; } else { text[q - 1] = b'0' + x as u8; }
  end
}
fn main() {
  let mut seed = 12345u32; let mut text = vec![0u8; N * 21];
  let mut values: Vec<u64> = (0..N).map(|_| { let x = (next(&mut seed) as u64) << 40 | (next(&mut seed) as u64) << 20 | next(&mut seed) as u64; x >> (next(&mut seed) % 64) }).collect();
  let mut sum = 0u64; let mut size = 0;
  for round in 0..6 {
    let mut end = 0;
    for &x in &values { end = put(&mut text, end, x); text[end] = b'\n'; end += 1; }
    size += end;
    let mut p = 0;
    while p < end {
      let mut x = 0u64;
      while text[p] >= b'0' && text[p] <= b'9' { x = x.wrapping_mul(10).wrapping_add((text[p] - b'0') as u64); p += 1; }
      sum = sum.wrapping_mul(31).wrapping_add(x); p += 1;
    }
    values[round * 1000] ^= 0xFFFF;
  }
  println!("{} {}", size, sum);
}
