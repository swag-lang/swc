const N: usize = 4000000;
fn next(seed: &mut u32) -> u32 { *seed = seed.wrapping_mul(1664525).wrapping_add(1013904223); *seed >> 8 }
#[derive(Clone, Copy)] struct Item<'a> { at: &'a [u8], size: usize }
fn item_of(p: &[u8]) -> Item { let mut size = 1; if p[0] == b'[' { while p[size - 1] != b']' { size += 1; } } Item { at: p, size } }
fn accepts(it: Item, c: u8) -> bool {
  if c == 0 { return false; }
  if it.at[0] == b'.' { return c != b'\n'; }
  if it.at[0] != b'[' { return it.at[0] == c; }
  let mut i = 1;
  while i < it.size - 1 {
    if it.at[i + 1] == b'-' && i + 2 < it.size - 1 { if c >= it.at[i] && c <= it.at[i + 2] { return true; } i += 2; }
    else if it.at[i] == c { return true; }
    i += 1;
  }
  false
}
fn find(p: &[u8], s: &[u8]) -> i64 {
  if p[0] == 0 { return 0; }
  let it = item_of(p); let many = p[it.size];
  if many == b'*' || many == b'+' || many == b'?' {
    let mut most = 0i64; let least = (many == b'+') as i64; let limit = if many == b'?' { 1 } else { 1000 };
    while most < limit && accepts(it, s[most as usize]) { most += 1; }
    while most >= least { let rest = find(&p[it.size + 1..], &s[most as usize..]); if rest >= 0 { return most + rest; } most -= 1; }
    return -1;
  }
  if !accepts(it, s[0]) { return -1; }
  let rest = find(&p[it.size..], &s[1..]);
  if rest < 0 { -1 } else { rest + 1 }
}
fn main() {
  let letters = b"etaoin shrdlu.,\n0123456789@ab"; let mut seed = 12345u32; let mut text = vec![0u8; N + 1];
  for i in 0..N { text[i] = letters[next(&mut seed) as usize % letters.len()]; }
  let patterns: [&[u8]; 6] = [b"[a-z]+@[a-z]+\0", b"th?e\0", b"[0-9]+\\.[0-9]*\0", b"a.*b\0", b"s[aeiou]+n?t\0", b"[0-9][0-9][0-9]+ [a-z]\0"];
  let (mut sum, mut found) = (0u64, 0);
  for p in patterns { let mut i = 0; while i < N {
    let size = find(p, &text[i..]);
    if size > 0 { found += 1; sum = sum.wrapping_mul(31).wrapping_add((i as i64 ^ size) as u64); i += size as usize; } else { i += 1; }
  } }
  println!("{} {}", found, sum);
}
