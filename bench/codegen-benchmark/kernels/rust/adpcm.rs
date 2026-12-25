const N: usize = 12000000;
const STEPS: [i32; 89] = [7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31, 34, 37, 41, 45, 50, 55, 60, 66, 73, 80, 88, 97, 107, 118, 130, 143, 157, 173, 190, 209, 230, 253, 279, 307, 337, 371, 408, 449, 494, 544, 598, 658, 724, 796, 876, 963, 1060, 1166, 1282, 1411, 1552, 1707, 1878, 2066, 2272, 2499, 2749, 3024, 3327, 3660, 4026, 4428, 4871, 5358, 5894, 6484, 7132, 7845, 8630, 9493, 10442, 11487, 12635, 13899, 15289, 16818, 18500, 20350, 22385, 24623, 27086, 29794, 32767];
const MOVES: [i32; 8] = [-1, -1, -1, -1, 2, 4, 6, 8];
fn next(seed: &mut u32) -> u32 { *seed = seed.wrapping_mul(1664525).wrapping_add(1013904223); *seed >> 8 }
#[derive(Default)] struct State { value: i32, index: i32 }
fn clamp(x: i32, low: i32, high: i32) -> i32 { if x < low { low } else if x > high { high } else { x } }
impl State {
  fn step(&mut self, c: i32) {
    let step = STEPS[self.index as usize]; let mut diff = step >> 3;
    if c & 4 != 0 { diff += step; }
    if c & 2 != 0 { diff += step >> 1; }
    if c & 1 != 0 { diff += step >> 2; }
    self.value = clamp(if c & 8 != 0 { self.value - diff } else { self.value + diff }, -32768, 32767);
    self.index = clamp(self.index + MOVES[(c & 7) as usize], 0, 88);
  }
  fn encode(&mut self, x: i32) -> i32 {
    let step = STEPS[self.index as usize]; let mut diff = x - self.value; let mut c = 0;
    if diff < 0 { c = 8; diff = -diff; }
    if diff >= step { c |= 4; diff -= step; }
    if diff >= step >> 1 { c |= 2; diff -= step >> 1; }
    if diff >= step >> 2 { c |= 1; }
    self.step(c);
    c
  }
}
fn main() {
  let mut seed = 12345u32; let mut sound = vec![0i16; N]; let mut back = vec![0i16; N]; let mut code = vec![0u8; N / 2];
  let (mut level, mut speed) = (0i32, 0i32);
  for i in 0..N {
    speed += (next(&mut seed) % 401) as i32 - 200 - level / 64;
    speed -= speed / 16;
    level = clamp(level + speed, -32768, 32767);
    sound[i] = level as i16;
  }
  let mut state = State::default(); let mut out = State::default();
  for i in 0..N / 2 { let low = state.encode(sound[i * 2] as i32); code[i] = (low | state.encode(sound[i * 2 + 1] as i32) << 4) as u8; }
  for i in 0..N / 2 { out.step((code[i] & 15) as i32); back[i * 2] = out.value as i16; out.step((code[i] >> 4) as i32); back[i * 2 + 1] = out.value as i16; }
  let mut error = 0i64; let mut sum = 0u64;
  for i in 0..N { let d = sound[i] as i32 - back[i] as i32; error += (if d < 0 { -d } else { d }) as i64; }
  for i in 0..N / 2 { sum = sum.wrapping_mul(31).wrapping_add(code[i] as u64); }
  println!("{} {}", error, sum);
}
