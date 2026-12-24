const TENS: [f64; 16] = [1.0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11, 1e12, 1e13, 1e14, 1e15];
struct Writer { doc: Vec<u8>, seed: u32 }
impl Writer {
  fn next(&mut self) -> u32 { self.seed = self.seed.wrapping_mul(1664525).wrapping_add(1013904223); self.seed >> 8 }
  fn put(&mut self, s: &str) { self.doc.extend_from_slice(s.as_bytes()); }
  fn number(&mut self, v: u32) { self.put(&v.to_string()); }
  fn word(&mut self) { let n = 3 + self.next() % 9; self.put("\""); for _ in 0..n { if self.next() % 40 == 0 { self.put("\\n"); } else { let c = b'a' + (self.next() % 26) as u8; self.doc.push(c); } } self.put("\""); }
  fn write(&mut self) {
    self.put("[");
    for i in 0..200000 {
      if i != 0 { self.put(",\n"); }
      self.put("  {\"id\": "); self.number(i); self.put(", \"name\": "); self.word(); self.put(", \"tags\": [");
      for k in 0..self.next() % 4 { if k != 0 { self.put(", "); } self.word(); }
      self.put("], \"place\": [-"); let v = self.next() % 1000; self.number(v); self.put("."); let v = 100 + self.next() % 900; self.number(v);
      self.put(", "); let v = self.next() % 100; self.number(v); self.put(".5e2], \"on\": ");
      let on = self.next() % 2 != 0; self.put(if on { "true" } else { "false" }); self.put(", \"next\": null}");
    }
    self.put("]\n");
  }
}
struct Reader<'a> { doc: &'a [u8], at: usize, total: i64, hash: u32, counts: [i64; 6] }
impl Reader<'_> {
  fn peek(&self) -> u8 { self.doc[self.at] }
  fn take(&mut self) -> u8 { self.at += 1; self.doc[self.at - 1] }
  fn digit(&self) -> bool { self.peek().is_ascii_digit() }
  fn blank(&mut self) { while matches!(self.peek(), b' ' | b'\n' | b'\t' | b'\r') { self.at += 1; } }
  fn expect(&mut self, s: &[u8]) -> bool { for &b in s { if self.take() != b { return false; } } true }
  fn text(&mut self) -> bool {
    self.at += 1;
    loop {
      let mut c = self.take();
      if c == b'"' { return true; }
      if c < b' ' { return false; }
      if c == b'\\' { c = self.take(); match c { b'n' => c = b'\n', b't' => c = b'\t', b'"' | b'\\' => {} _ => return false } }
      self.hash = (self.hash ^ c as u32).wrapping_mul(16777619);
    }
  }
  fn number(&mut self) -> bool {
    let minus = self.peek() == b'-'; if minus { self.at += 1; }
    if !self.digit() { return false; }
    let mut v = 0u64; let mut scale = 0i32;
    while self.digit() { v = v.wrapping_mul(10).wrapping_add((self.take() - b'0') as u64); }
    if self.peek() == b'.' { self.at += 1; while self.digit() { v = v.wrapping_mul(10).wrapping_add((self.take() - b'0') as u64); scale -= 1; } }
    if self.peek() == b'e' { self.at += 1; let less = self.peek() == b'-'; let mut e = 0i32; if less { self.at += 1; } while self.digit() { e = e.wrapping_mul(10).wrapping_add((self.take() - b'0') as i32); } scale += if less { -e } else { e }; }
    if scale < -15 || scale > 15 { return false; }
    let whole = v as i64 as f64; let d = if scale < 0 { whole / TENS[-scale as usize] } else { whole * TENS[scale as usize] };
    self.total += ((if minus { -d } else { d }) * 100.0) as i64; true
  }
  fn object(&mut self, depth: i32) -> bool {
    self.at += 1; self.blank(); if self.peek() == b'}' { self.at += 1; return true; }
    loop {
      self.blank(); if self.peek() != b'"' || !self.text() { return false; }
      self.blank(); if self.take() != b':' || !self.value(depth + 1) { return false; }
      self.blank(); match self.take() { b'}' => return true, b',' => {} _ => return false }
    }
  }
  fn array(&mut self, depth: i32) -> bool {
    self.at += 1; self.blank(); if self.peek() == b']' { self.at += 1; return true; }
    loop { if !self.value(depth + 1) { return false; } self.blank(); match self.take() { b']' => return true, b',' => {} _ => return false } }
  }
  fn value(&mut self, depth: i32) -> bool {
    if depth > 64 { return false; }
    self.blank();
    match self.peek() {
      b'{' => { self.counts[0] += 1; self.object(depth) }
      b'[' => { self.counts[1] += 1; self.array(depth) }
      b'"' => { self.counts[2] += 1; self.text() }
      b't' => { self.counts[3] += 1; self.expect(b"true") }
      b'f' => { self.counts[3] += 1; self.expect(b"false") }
      b'n' => { self.counts[4] += 1; self.expect(b"null") }
      _ => { self.counts[5] += 1; self.number() }
    }
  }
}
fn main() {
  let mut w = Writer { doc: Vec::new(), seed: 12345 }; w.write();
  let mut r = Reader { doc: &w.doc, at: 0, total: 0, hash: 2166136261, counts: [0; 6] }; let mut ok = true;
  for _ in 0..8 { r.at = 0; ok &= r.value(0); }
  let c = r.counts; println!("{} {} {} {} {} {} {} {} {} {}", r.doc.len(), r.total, r.hash, c[0], c[1], c[2], c[3], c[4], c[5], ok as i32);
}
