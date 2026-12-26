const N: usize = 1 << 20;
fn quarter(x: &mut [u32; 16], a: usize, b: usize, c: usize, d: usize) {
  x[a] = x[a].wrapping_add(x[b]); x[d] = (x[d] ^ x[a]).rotate_left(16);
  x[c] = x[c].wrapping_add(x[d]); x[b] = (x[b] ^ x[c]).rotate_left(12);
  x[a] = x[a].wrapping_add(x[b]); x[d] = (x[d] ^ x[a]).rotate_left(8);
  x[c] = x[c].wrapping_add(x[d]); x[b] = (x[b] ^ x[c]).rotate_left(7);
}
fn encrypt(state: &mut [u32; 16], text: &mut [u8]) {
  for block in text.chunks_exact_mut(64) {
    let mut x = *state;
    for _ in 0..10 {
      quarter(&mut x, 0, 4, 8, 12); quarter(&mut x, 1, 5, 9, 13); quarter(&mut x, 2, 6, 10, 14); quarter(&mut x, 3, 7, 11, 15);
      quarter(&mut x, 0, 5, 10, 15); quarter(&mut x, 1, 6, 11, 12); quarter(&mut x, 2, 7, 8, 13); quarter(&mut x, 3, 4, 9, 14);
    }
    for i in 0..16 {
      let word = x[i].wrapping_add(state[i]);
      block[i * 4] ^= word as u8; block[i * 4 + 1] ^= (word >> 8) as u8;
      block[i * 4 + 2] ^= (word >> 16) as u8; block[i * 4 + 3] ^= (word >> 24) as u8;
    }
    state[12] = state[12].wrapping_add(1);
  }
}
fn main() {
  let mut state = [0u32; 16];
  state[0] = 0x61707865; state[1] = 0x3320646e; state[2] = 0x79622d32; state[3] = 0x6b206574;
  for i in 4..12 { state[i] = 0x03020100u32.wrapping_add((i as u32 - 4) * 0x04040404); }
  let mut text: Vec<u8> = (0..N).map(|i| (i * 7 + (i >> 9)) as u8).collect();
  for round in 0..80 { state[13] = round; encrypt(&mut state, &mut text); }
  let mut sum = 0u64;
  for &c in &text { sum = sum.wrapping_mul(31).wrapping_add(c as u64); }
  println!("{} {}", state[12], sum);
}
