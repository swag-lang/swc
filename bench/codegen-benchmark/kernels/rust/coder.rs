const N: usize = 3000000;
const WORDS: &[u8] = b"the quick brown fox jumps over a lazy dog and then runs to the river, where it drinks. ";
struct Encoder { low: u64, range: u32, left: u32, held: u8, at: usize, packed: Vec<u8> }
struct Decoder<'a> { range: u32, code: u32, at: usize, packed: &'a [u8] }
fn next(seed: &mut u32) -> u32 { *seed = seed.wrapping_mul(1664525).wrapping_add(1013904223); *seed >> 8 }
impl Encoder {
  fn shift(&mut self) {
    if (self.low as u32) < 0xFF000000 || self.low >> 32 != 0 {
      let carry = (self.low >> 32) as u8; let mut held = self.held;
      loop { self.packed[self.at] = held.wrapping_add(carry); self.at += 1; held = 0xFF; self.left -= 1; if self.left == 0 { break; } }
      self.held = (self.low >> 24) as u8;
    }
    self.left += 1; self.low = (self.low & 0x00FFFFFF) << 8;
  }
  fn put(&mut self, odd: &mut u16, bit: u32) {
    let bound = (self.range >> 11) * *odd as u32;
    if bit == 0 { self.range = bound; *odd += (2048 - *odd) >> 5; } else { self.low += bound as u64; self.range -= bound; *odd -= *odd >> 5; }
    while self.range < 1 << 24 { self.range <<= 8; self.shift(); }
  }
}
impl Decoder<'_> {
  fn get(&mut self, odd: &mut u16) -> u32 {
    let bound = (self.range >> 11) * *odd as u32; let bit;
    if self.code < bound { self.range = bound; *odd += (2048 - *odd) >> 5; bit = 0; } else { self.code -= bound; self.range -= bound; *odd -= *odd >> 5; bit = 1; }
    while self.range < 1 << 24 { self.range <<= 8; self.code = self.code << 8 | self.packed[self.at] as u32; self.at += 1; }
    bit
  }
}
fn main() {
  let mut text = vec![0u8; N]; let mut back = vec![0u8; N]; let mut seed = 12345u32; let mut from = 0usize;
  for c in text.iter_mut() { if next(&mut seed) % 9 == 0 { from = (next(&mut seed) % 87) as usize; } *c = WORDS[from]; from = if from == 86 { 0 } else { from + 1 }; }
  let mut e = Encoder { low: 0, range: 0xFFFFFFFF, left: 1, held: 0, at: 0, packed: vec![0u8; N * 2] };
  let mut odds = vec![[1024u16; 256]; 256]; let mut last = 0u8;
  for &c in &text {
    let mut node = 1usize;
    for k in (0..8).rev() { let bit = c as u32 >> k & 1; e.put(&mut odds[last as usize][node], bit); node = node * 2 + bit as usize; }
    last = c;
  }
  for _ in 0..5 { e.shift(); }
  let mut d = Decoder { range: 0xFFFFFFFF, code: 0, at: 1, packed: &e.packed };
  for _ in 0..4 { d.code = d.code << 8 | d.packed[d.at] as u32; d.at += 1; }
  for row in odds.iter_mut() { row.fill(1024); }
  last = 0;
  for b in back.iter_mut() { let mut node = 1usize; while node < 256 { node = node * 2 + d.get(&mut odds[last as usize][node]) as usize; } last = node as u8; *b = last; }
  let mut wrong = 0; let mut sum = 0u64;
  for i in 0..N { wrong += (back[i] != text[i]) as i32; }
  for i in 0..e.at { sum = sum.wrapping_mul(31).wrapping_add(e.packed[i] as u64); }
  println!("{} {} {}", e.at, wrong, sum);
}
