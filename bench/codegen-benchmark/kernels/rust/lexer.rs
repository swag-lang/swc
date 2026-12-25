const N: usize = 24000000; const NAMES: usize = 16384;
const NAME: i32 = 0; const KEYWORD: i32 = 1; const NUMBER: i32 = 2; const TEXT: i32 = 3; const SIGN: i32 = 4;
#[derive(Clone, Copy)] struct Token { kind: i32, first: i32, size: i32 }
#[derive(Clone, Copy)] struct Name { hash: u32, first: i32, size: i32, count: i32 }
static KEYWORDS: [&[u8]; 12] = [b"if", b"else", b"while", b"for", b"return", b"func", b"var", b"let", b"struct", b"enum", b"break", b"continue"];
static SIGNS: &[u8; 16] = b"+-*/=<>(){}[];,.";
fn next(seed: &mut u32) -> u32 { *seed = seed.wrapping_mul(1664525).wrapping_add(1013904223); *seed >> 8 }
fn put(source: &mut [u8], mut at: usize, s: &[u8]) -> usize { for &c in s { source[at] = c; at += 1; } at }
fn write(source: &mut [u8]) {
  let mut seed = 12345u32; let s = &mut seed; let mut at = 0;
  while at < N - 64 {
    let kind = next(s) % 16;
    if kind < 6 {
      let name = next(s) % 3000; source[at] = b'a' + (name % 26) as u8; at += 1;
      for i in 0..2 + name % 7 { source[at] = b'a' + ((name * (i + 3) >> 2) % 26) as u8; at += 1; }
      if name & 3 == 0 { source[at] = b'_'; source[at + 1] = b'0' + (name % 10) as u8; at += 2; }
    } else if kind < 8 { at = put(source, at, KEYWORDS[(next(s) % 12) as usize]); }
    else if kind < 10 { let digits = 1 + next(s) % 6; for _ in 0..digits { source[at] = b'0' + (next(s) % 10) as u8; at += 1; } }
    else if kind == 10 {
      source[at] = b'"'; at += 1; let mut i = next(s) % 12;
      while i > 0 { at = put(source, at, if i == 5 { b"\\\"" } else { b"x" }); i -= 1; }
      source[at] = b'"'; at += 1;
    }
    else if kind == 11 && next(s) % 4 == 0 { at = put(source, at, b"// a comment, until the end\n"); }
    else { source[at] = SIGNS[(next(s) % 16) as usize]; at += 1; }
    if next(s) % 3 != 0 || kind < 10 { source[at] = if next(s) % 8 == 0 { b'\n' } else { b' ' }; at += 1; }
  }
  source[at] = 0;
}
fn is_letter(c: u8) -> bool { (c >= b'a' && c <= b'z') || (c >= b'A' && c <= b'Z') || c == b'_' }
fn is_digit(c: u8) -> bool { c >= b'0' && c <= b'9' }
fn is_keyword(s: &[u8]) -> bool { for k in KEYWORDS.iter() { if *k == s { return true; } } false }
fn count(names: &mut [Name], source: &[u8], hash: u32, first: usize, size: usize) {
  let mut at = hash as usize % NAMES;
  while names[at].size != 0 {
    let n = &mut names[at]; let f = n.first as usize;
    if n.hash == hash && n.size as usize == size && source[f..f + size] == source[first..first + size] { n.count += 1; return; }
    at = (at + 1) % NAMES;
  }
  names[at] = Name { hash, first: first as i32, size: size as i32, count: 1 };
}
fn main() {
  let mut source = vec![0u8; N + 64]; let mut tokens = vec![Token { kind: 0, first: 0, size: 0 }; N / 2];
  let mut names = vec![Name { hash: 0, first: 0, size: 0, count: 0 }; NAMES];
  write(&mut source);
  let (mut made, mut lines, mut at, mut numbers) = (0usize, 0i64, 0usize, 0u64);
  loop {
    let c = source[at];
    if c == 0 { break; }
    if c == b' ' { at += 1; continue; }
    if c == b'\n' { lines += 1; at += 1; continue; }
    let first = at; let mut kind = SIGN;
    if is_letter(c) {
      let mut hash = 2166136261u32;
      while is_letter(source[at]) || is_digit(source[at]) { hash = (hash ^ source[at] as u32).wrapping_mul(16777619); at += 1; }
      kind = if is_keyword(&source[first..at]) { KEYWORD } else { NAME };
      if kind == NAME { count(&mut names, &source, hash, first, at - first); }
    } else if is_digit(c) {
      let mut v = 0u64;
      while is_digit(source[at]) { v = v * 10 + (source[at] - b'0') as u64; at += 1; }
      numbers += v; kind = NUMBER;
    } else if c == b'"' {
      at += 1;
      while source[at] != b'"' { at += if source[at] == b'\\' { 2 } else { 1 }; }
      at += 1; kind = TEXT;
    } else if c == b'/' && source[at + 1] == b'/' {
      while source[at] != 0 && source[at] != b'\n' { at += 1; }
      continue;
    } else { at += 1; }
    tokens[made] = Token { kind, first: first as i32, size: (at - first) as i32 }; made += 1;
  }
  let (mut kinds, mut sum, mut distinct) = ([0i64; 5], 0u64, 0i64);
  for t in &tokens[..made] { kinds[t.kind as usize] += 1; sum = sum.wrapping_mul(31).wrapping_add((t.first + t.size) as u64); }
  for n in &names { if n.size != 0 { distinct += 1; sum = sum.wrapping_add(n.count as u64 * n.hash as u64); } }
  println!("{} {} {} {} {} {} {} {} {}", lines, kinds[0], kinds[1], kinds[2], kinds[3], kinds[4], distinct, numbers, sum);
}
