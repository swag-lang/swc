const W: usize = 1024; const H: usize = 1024;
type Table = [[i32; 8]; 8];
fn next(seed: &mut u32) -> u32 { *seed = seed.wrapping_mul(1664525).wrapping_add(1013904223); *seed >> 8 }
fn cosine(a: usize) -> i32 {
  let c = [2048, 2009, 1892, 1703, 1448, 1138, 784, 400, 0]; let a = a & 31;
  if a <= 8 { c[a] } else if a <= 16 { -c[16 - a] } else if a <= 24 { -c[a - 16] } else { c[32 - a] }
}
fn forward(table: &Table, from: &[u8], into: &mut [i32; 64]) {
  let mut half = [0i32; 64];
  for y in 0..8 { for k in 0..8 {
    let mut s = 0;
    for x in 0..8 { s += (from[y * W + x] as i32 - 128) * table[k][x]; }
    half[y * 8 + k] = (s + 128) >> 8;
  } }
  for x in 0..8 { for k in 0..8 {
    let mut s = 0;
    for y in 0..8 { s += half[y * 8 + x] * table[k][y]; }
    into[k * 8 + x] = (s + 32768) >> 16;
  } }
}
fn backward(table: &Table, from: &[i32; 64], into: &mut [u8]) {
  let mut half = [0i32; 64];
  for x in 0..8 { for y in 0..8 {
    let mut s = 0;
    for k in 0..8 { s += from[k * 8 + x] * table[k][y]; }
    half[y * 8 + x] = (s + 128) >> 8;
  } }
  for y in 0..8 { for x in 0..8 {
    let mut s = 0;
    for k in 0..8 { s += half[y * 8 + k] * table[k][x]; }
    s = ((s + 32768) >> 16) + 128;
    into[y * W + x] = if s < 0 { 0 } else if s > 255 { 255 } else { s as u8 };
  } }
}
fn main() {
  let mut seed = 12345u32; let mut image = vec![0u8; W * H]; let mut result = vec![0u8; W * H];
  let mut table: Table = [[0; 8]; 8]; let mut steps = [0i32; 64]; let mut zigzag = [0u8; 64];
  for k in 0..8 { for x in 0..8 { table[k][x] = if k == 0 { 1448 } else { cosine((2 * x + 1) * k) }; } }
  let mut at = 0;
  for d in 0..15 { for i in 0..d + 1 {
    let y = if d & 1 != 0 { i } else { d - i }; let x = d - y;
    if x < 8 && y < 8 { zigzag[at] = (y * 8 + x) as u8; at += 1; }
  } }
  for i in 0..64 { steps[i] = 6 + (i / 8 + i % 8) as i32 * 4; }
  let mut level = 0i32;
  for y in 0..H { for x in 0..W {
    level += (next(&mut seed) % 17) as i32 - 8; level = if level < -40 { -40 } else if level > 40 { 40 } else { level };
    image[y * W + x] = (((x ^ y) & 127) as i32 + 64 + level) as u8;
  } }
  let (mut sum, mut error, mut runs, mut coded) = (0u64, 0u64, 0i64, 0i64);
  for round in 0..8 {
    for y in (0..H).step_by(8) { for x in (0..W).step_by(8) {
      let (mut block, mut back) = ([0i32; 64], [0i32; 64]);
      forward(&table, &image[y * W + x..], &mut block);
      let mut run = 0i32;
      for i in 0..64 {
        let k = zigzag[i] as usize;
        let step = steps[k] + round * 2; let v = block[k];
        let q = (if v < 0 { v - step / 2 } else { v + step / 2 }) / step;
        back[k] = q * step;
        if q == 0 { run += 1; continue; }
        sum = sum.wrapping_mul(31).wrapping_add((q * 64 + run) as i64 as u64); runs += run as i64; run = 0; coded += 1;
      }
      backward(&table, &back, &mut result[y * W + x..]);
    } }
    for i in 0..W * H { let d = image[i] as i32 - result[i] as i32; error += (d * d) as u64; }
  }
  println!("{} {} {} {}", runs, coded, error, sum);
}
