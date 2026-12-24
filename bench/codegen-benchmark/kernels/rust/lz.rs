const N: usize = 16_000_000;
fn next(seed: &mut u32) -> u32 { *seed = seed.wrapping_mul(1664525).wrapping_add(1013904223); *seed >> 8 }
fn write_text(text: &mut [u8]) {
  let mut seed = 12345u32; let mut words = vec![[0u8; 8]; 4096]; let mut sizes = vec![0usize; 4096];
  for i in 0..4096 { sizes[i] = (2 + next(&mut seed) % 7) as usize; for k in 0..8 { words[i][k] = b'a' + (next(&mut seed) % 26) as u8; } }
  let mut at = 0;
  while at < N {
    let first = next(&mut seed) % 4096; let w = (first * (next(&mut seed) % 4096) >> 12) as usize;
    for k in 0..sizes[w] { if at < N { text[at] = words[w][k]; at += 1; } }
    if at < N { text[at] = b' '; at += 1; }
  }
}
fn read32(p: &[u8], at: usize) -> u32 { u32::from_le_bytes([p[at], p[at + 1], p[at + 2], p[at + 3]]) }
fn put_length(packed: &mut [u8], mut o: usize, mut n: usize) -> usize { while n >= 255 { packed[o] = 255; o += 1; n -= 255; } packed[o] = n as u8; o + 1 }
fn put_run(packed: &mut [u8], mut o: usize, run: &[u8]) -> usize {
  if run.len() >= 15 { o = put_length(packed, o, run.len() - 15); }
  for k in 0..run.len() { packed[o + k] = run[k]; }
  o + run.len()
}
fn compress(text: &[u8], packed: &mut [u8], table: &mut [u32]) -> usize {
  let (mut i, mut start, mut o) = (0usize, 0usize, 0usize);
  while i + 12 < N {
    let v = read32(text, i); let h = (v.wrapping_mul(2654435761) >> 16) as usize;
    let from = table[h] as isize - 1; table[h] = (i + 1) as u32;
    if from < 0 || i as isize - from > 65535 || read32(text, from as usize) != v { i += 1; continue; }
    let from = from as usize; let mut size = 4; let run = i - start;
    while i + size < N - 5 && text[from + size] == text[i + size] { size += 1; }
    packed[o] = (run.min(15) << 4 | (size - 4).min(15)) as u8; o += 1;
    o = put_run(packed, o, &text[start..start + run]);
    packed[o] = (i - from) as u8; packed[o + 1] = ((i - from) >> 8) as u8; o += 2;
    if size - 4 >= 15 { o = put_length(packed, o, size - 4 - 15); }
    i += size; start = i;
  }
  packed[o] = ((N - start).min(15) << 4) as u8; o += 1;
  put_run(packed, o, &text[start..N])
}
fn read_length(packed: &[u8], i: &mut usize) -> usize { let mut n = 0; loop { let b = packed[*i]; *i += 1; n += b as usize; if b != 255 { return n; } } }
fn expand(packed: &[u8], back: &mut [u8]) -> usize {
  let (mut i, mut o) = (0usize, 0usize);
  while i < packed.len() {
    let token = packed[i] as usize; i += 1; let mut run = token >> 4; let mut size = (token & 15) + 4;
    if run == 15 { run += read_length(packed, &mut i); }
    for k in 0..run { back[o + k] = packed[i + k]; }
    i += run; o += run;
    if i >= packed.len() { break; }
    let far = packed[i] as usize | (packed[i + 1] as usize) << 8; i += 2;
    if size == 19 { size += read_length(packed, &mut i); }
    for k in 0..size { back[o + k] = back[o + k - far]; }
    o += size;
  }
  o
}
fn main() {
  let mut text = vec![0u8; N]; let mut packed = vec![0u8; N + N / 8]; let mut back = vec![0u8; N]; let mut table = vec![0u32; 65536];
  write_text(&mut text); let (mut count, mut size) = (0, 0);
  for _ in 0..3 { table.fill(0); count = compress(&text, &mut packed, &mut table); size = expand(&packed[..count], &mut back); }
  let mut h = 2166136261u32; for b in &packed[..count] { h = (h ^ *b as u32).wrapping_mul(16777619); }
  println!("{} {} {}", count, h, (size == N && text == back) as i32);
}
