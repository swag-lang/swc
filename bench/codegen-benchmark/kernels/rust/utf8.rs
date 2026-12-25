const N: usize = 8000000;
fn next(seed: &mut u32) -> u32 { *seed = seed.wrapping_mul(1664525).wrapping_add(1013904223); *seed >> 8 }
fn encode(to: &mut [u8], at: usize, c: u32) -> usize {
  if c < 0x80 { to[at] = c as u8; return at + 1; }
  if c < 0x800 { to[at] = (0xC0 | c >> 6) as u8; to[at + 1] = (0x80 | (c & 63)) as u8; return at + 2; }
  if c < 0x10000 {
    to[at] = (0xE0 | c >> 12) as u8; to[at + 1] = (0x80 | (c >> 6 & 63)) as u8; to[at + 2] = (0x80 | (c & 63)) as u8; return at + 3;
  }
  to[at] = (0xF0 | c >> 18) as u8; to[at + 1] = (0x80 | (c >> 12 & 63)) as u8;
  to[at + 2] = (0x80 | (c >> 6 & 63)) as u8; to[at + 3] = (0x80 | (c & 63)) as u8; at + 4
}
struct Letter { code: u32, size: usize }
fn decode(from: &[u8], at: usize, end: usize) -> Letter {
  let bad = Letter { code: 0xFFFD, size: 1 };
  let a = from[at] as u32;
  if a < 0x80 { return Letter { code: a, size: 1 }; }
  if a < 0xC2 || a > 0xF4 { return bad; }
  let size = if a < 0xE0 { 2 } else if a < 0xF0 { 3 } else { 4 };
  if at + size > end { return bad; }
  let mut code = a & (0x7F >> size);
  for i in 1..size {
    let b = from[at + i] as u32;
    if b & 0xC0 != 0x80 { return bad; }
    code = code << 6 | (b & 63);
  }
  if (size == 3 && code < 0x800) || (size == 4 && code < 0x10000) || (code >= 0xD800 && code < 0xE000) || code > 0x10FFFF { return bad; }
  Letter { code, size }
}
fn main() {
  let mut seed = 12345u32; let mut text = vec![0u8; N * 4]; let mut again = vec![0u8; N * 4]; let mut units = vec![0u16; N * 2];
  let mut size = 0;
  for i in 0..N {
    let kind = if i % 64 < 40 { 0 } else { next(&mut seed) % 16 }; let c = next(&mut seed);
    size = encode(&mut text, size, if kind < 8 { 32 + c % 95 } else if kind < 12 { 0x400 + c % 256 } else if kind < 15 { 0x4E00 + c % 20000 } else { 0x1F600 + c % 80 });
  }
  for _ in 0..1000 { let at = (next(&mut seed) % size as u32) as usize; text[at] = 0xFF; }
  let (mut sum, mut count, mut bad, mut length, mut at) = (0u64, 0, 0, 0, 0);
  while at < size {
    let l = decode(&text, at, size);
    at += l.size; if l.code == 0xFFFD { bad += 1; }
    if l.code < 0x10000 { units[count] = l.code as u16; count += 1; }
    else { units[count] = (0xD7C0 + (l.code >> 10)) as u16; units[count + 1] = (0xDC00 | (l.code & 0x3FF)) as u16; count += 2; }
  }
  let mut i = 0;
  while i < count {
    let mut c = units[i] as u32; i += 1;
    if c >= 0xD800 && c < 0xDC00 { c = ((c - 0xD7C0) << 10) + (units[i] as u32 - 0xDC00); i += 1; }
    length = encode(&mut again, length, c);
  }
  for i in 0..length { sum = sum.wrapping_mul(31).wrapping_add(again[i] as u64); }
  println!("{} {} {} {} {}", size, count, bad, length, sum);
}
