const ROWS: u32 = 600000;
fn next(seed: &mut u32) -> u32 { *seed = seed.wrapping_mul(1664525).wrapping_add(1013904223); *seed >> 8 }
const NAMES: [&str; 8] = ["paris", "oslo", "rome", "lisbon", "\"new, york\"", "kyoto", "lima", "cairo"];
fn put(text: &mut Vec<u8>, mut x: u32) {
  let mut digits = [0u8; 10]; let mut n = 0;
  loop { digits[n] = b'0' + (x % 10) as u8; n += 1; x /= 10; if x == 0 { break; } }
  while n > 0 { n -= 1; text.push(digits[n]); }
}
fn field<'a>(text: &'a [u8], at: &mut usize) -> &'a [u8] {
  let mut p = *at;
  if text[p] == b'"' {
    p += 1; let s = p; while text[p] != b'"' { p += 1; }
    *at = p + 2; &text[s..p]
  } else {
    let s = p; while text[p] != b',' && text[p] != b'\n' { p += 1; }
    *at = p + 1; &text[s..p]
  }
}
fn whole(f: &[u8]) -> i64 {
  let minus = f[0] == b'-'; let mut x = 0i64;
  for &c in &f[minus as usize..] { x = x * 10 + (c as i64 - 48); }
  if minus { -x } else { x }
}
fn real(f: &[u8]) -> f64 {
  let (mut x, mut scale, mut part) = (0f64, 1f64, false);
  for &c in f { if c == b'.' { part = true; continue; } x = x * 10.0 + (c as i32 - 48) as f64; if part { scale *= 10.0; } }
  x / scale
}
fn main() {
  let mut seed = 12345u32; let mut text = Vec::with_capacity(ROWS as usize * 64);
  for i in 0..ROWS {
    put(&mut text, i); text.push(b',');
    text.extend_from_slice(NAMES[(next(&mut seed) % 8) as usize].as_bytes()); text.push(b',');
    if next(&mut seed) % 4 == 0 { text.push(b'-'); }
    put(&mut text, next(&mut seed) % 100000); text.push(b',');
    put(&mut text, next(&mut seed) % 1000); text.push(b'.'); put(&mut text, 10 + next(&mut seed) % 90); text.push(b'\n');
  }
  let (mut total, mut count, mut price, mut ids) = ([0i64; 256], [0i64; 256], 0f64, 0u64);
  for _ in 0..8 {
    let mut at = 0;
    while at < text.len() {
      let id = field(&text, &mut at); let name = field(&text, &mut at); let amount = field(&text, &mut at); let cost = field(&text, &mut at);
      let mut h = 0u32; for &c in name { h = h.wrapping_mul(33).wrapping_add(c as u32); }
      let n = whole(amount);
      ids += whole(id) as u64; total[(h & 255) as usize] += n; count[(h & 255) as usize] += 1;
      price += n as f64 * real(cost);
    }
  }
  let mut sum = ids;
  for i in 0..256 { sum = sum.wrapping_mul(31).wrapping_add((total[i] ^ count[i]) as u64); }
  println!("{} {:.0}", sum, price);
}
