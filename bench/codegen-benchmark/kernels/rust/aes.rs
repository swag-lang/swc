const N: usize = 3000000;
struct Aes { box_: [u8; 256], tables: [[u32; 256]; 4], keys: [u32; 44] }
fn next(seed: &mut u32) -> u32 { *seed = seed.wrapping_mul(1664525).wrapping_add(1013904223); *seed >> 8 }
fn twice(x: u8) -> u8 { x << 1 ^ if x & 128 != 0 { 0x1B } else { 0 } }
impl Aes {
  fn new(key: [u32; 4]) -> Aes {
    let mut a = Aes { box_: [0; 256], tables: [[0; 256]; 4], keys: [0; 44] };
    let (mut p, mut q) = (1u8, 1u8);
    loop {
      p ^= twice(p);
      q ^= q << 1; q ^= q << 2; q ^= q << 4;
      if q & 128 != 0 { q ^= 9; }
      let x = q as u32 * 257;
      a.box_[p as usize] = (q as u32 ^ x >> 7 ^ x >> 6 ^ x >> 5 ^ x >> 4 ^ 0x63) as u8;
      if p == 1 { break; }
    }
    a.box_[0] = 0x63;
    for i in 0..256 {
      let s = a.box_[i]; let d = twice(s);
      let mut w = (d as u32) << 24 | (s as u32) << 16 | (s as u32) << 8 | (d ^ s) as u32;
      for t in 0..4 { a.tables[t][i] = w; w = w >> 8 | w << 24; }
    }
    a.keys[..4].copy_from_slice(&key);
    let mut round = 1u8;
    for i in 4..44 {
      let mut w = a.keys[i - 1];
      if i % 4 == 0 { w = a.boxes(w << 8 | w >> 24) ^ (round as u32) << 24; round = twice(round); }
      a.keys[i] = a.keys[i - 4] ^ w;
    }
    a
  }
  fn at(&self, x: u32) -> u32 { self.box_[(x & 255) as usize] as u32 }
  fn boxes(&self, x: u32) -> u32 { self.at(x >> 24) << 24 | self.at(x >> 16) << 16 | self.at(x >> 8) << 8 | self.at(x) }
  fn mix(&self, a: u32, b: u32, c: u32, d: u32) -> u32 { self.tables[0][(a >> 24) as usize] ^ self.tables[1][(b >> 16 & 255) as usize] ^ self.tables[2][(c >> 8 & 255) as usize] ^ self.tables[3][(d & 255) as usize] }
  fn last(&self, a: u32, b: u32, c: u32, d: u32) -> u32 { self.at(a >> 24) << 24 | self.at(b >> 16) << 16 | self.at(c >> 8) << 8 | self.at(d) }
  fn encrypt(&self, b: &mut [u32; 4]) {
    let k = &self.keys;
    let (mut s0, mut s1, mut s2, mut s3) = (b[0] ^ k[0], b[1] ^ k[1], b[2] ^ k[2], b[3] ^ k[3]);
    let mut r = 4;
    while r < 40 {
      let t0 = self.mix(s0, s1, s2, s3) ^ k[r]; let t1 = self.mix(s1, s2, s3, s0) ^ k[r + 1];
      let t2 = self.mix(s2, s3, s0, s1) ^ k[r + 2]; let t3 = self.mix(s3, s0, s1, s2) ^ k[r + 3];
      s0 = t0; s1 = t1; s2 = t2; s3 = t3; r += 4;
    }
    b[0] = self.last(s0, s1, s2, s3) ^ k[40]; b[1] = self.last(s1, s2, s3, s0) ^ k[41];
    b[2] = self.last(s2, s3, s0, s1) ^ k[42]; b[3] = self.last(s3, s0, s1, s2) ^ k[43];
  }
}
fn main() {
  let mut seed = 12345u32; let aes = Aes::new([0x2B7E1516, 0x28AED2A6, 0xABF71588, 0x09CF4F3C]);
  let mut check = [0x6BC1BEE2, 0x2E409F96, 0xE93D7E11, 0x7393172A]; let mut chain = [0u32; 4];
  aes.encrypt(&mut check);
  for _ in 0..N { for k in 0..4 { chain[k] ^= next(&mut seed); } aes.encrypt(&mut chain); }
  let mut sum = 0u64;
  for i in 0..N as u32 { let mut b = [1, 2, 3, i]; aes.encrypt(&mut b); sum = sum.wrapping_mul(31).wrapping_add((b[0] ^ b[1] ^ b[2] ^ b[3]) as u64); }
  println!("{} {} {}", check[0], chain[0] ^ chain[1] ^ chain[2] ^ chain[3], sum);
}
