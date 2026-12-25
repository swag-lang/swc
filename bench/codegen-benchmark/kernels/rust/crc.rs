const N: usize = 32000000;
fn next(seed: &mut u32) -> u32 { *seed = seed.wrapping_mul(1664525).wrapping_add(1013904223); *seed >> 8 }
fn crc(t: &[[u32; 256]; 8], data: &[u8]) -> u32 {
  let mut c = 0xFFFFFFFFu32;
  let chunks = data.chunks_exact(8); let rest = chunks.remainder();
  for p in chunks {
    let a = u32::from_le_bytes([p[0], p[1], p[2], p[3]]) ^ c; let b = u32::from_le_bytes([p[4], p[5], p[6], p[7]]);
    c = t[7][(a & 255) as usize] ^ t[6][(a >> 8 & 255) as usize] ^ t[5][(a >> 16 & 255) as usize] ^ t[4][(a >> 24) as usize]
      ^ t[3][(b & 255) as usize] ^ t[2][(b >> 8 & 255) as usize] ^ t[1][(b >> 16 & 255) as usize] ^ t[0][(b >> 24) as usize];
  }
  for &x in rest { c = (c >> 8) ^ t[0][((c ^ x as u32) & 255) as usize]; }
  !c
}
fn main() {
  let mut t = [[0u32; 256]; 8]; let mut seed = 12345u32;
  for i in 0..256 { let mut c = i as u32; for _ in 0..8 { c = if c & 1 != 0 { (c >> 1) ^ 0xEDB88320 } else { c >> 1 }; } t[0][i] = c; }
  for i in 0..256 { for k in 1..8 { t[k][i] = (t[k - 1][i] >> 8) ^ t[0][(t[k - 1][i] & 255) as usize]; } }
  let mut data = vec![0u8; N]; for x in data.iter_mut() { *x = next(&mut seed) as u8; }
  let mut sum = 0u64;
  for i in 0..12 { sum = sum.wrapping_mul(31).wrapping_add(crc(&t, &data[i..N - i * 2]) as u64); }
  println!("{}", sum);
}
