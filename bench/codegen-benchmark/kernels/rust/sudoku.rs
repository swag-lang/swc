struct Board { rows: [u16; 9], columns: [u16; 9], squares: [u16; 9], cells: [u8; 81], tries: i64 }
const PUZZLES: [&str; 4] = [
  "800000000003600000070090200050007000000045700000100030001000068008500010090000400",
  "000000010400000000020000000000050407008000300001090000300400200050100000000806000",
  "000000907000420180000705026100904000050000040000507009920108000034059000507000000",
  "100007090030020008009600500005300900010080002600004000300000010040000007007000300"];
fn bits(mut v: u32) -> i32 { let mut n = 0; while v != 0 { v &= v - 1; n += 1; } n }
fn lowest(mut v: u32) -> i32 { let mut n = 0; while v & 1 == 0 { v >>= 1; n += 1; } n }
impl Board {
  fn put(&mut self, at: usize, digit: i32) { let bit = 1u16 << digit; let (r, c) = (at / 9, at % 9); self.rows[r] ^= bit; self.columns[c] ^= bit; self.squares[r / 3 * 3 + c / 3] ^= bit; }
  fn free(&self, at: usize) -> u32 { let (r, c) = (at / 9, at % 9); !((self.rows[r] | self.columns[c] | self.squares[r / 3 * 3 + c / 3]) as u32) & 0x1FF }
  fn solve(&mut self) -> bool {
    let (mut best, mut least, mut choices) = (81, 10, 0u32);
    for at in 0..81 { if self.cells[at] == 0 {
      let f = self.free(at); let n = bits(f);
      if n < least { least = n; best = at; choices = f; if n < 2 { break; } }
    } }
    if best == 81 { return true; }
    while choices != 0 {
      let digit = lowest(choices); choices &= choices - 1;
      self.tries += 1; self.cells[best] = (digit + 1) as u8; self.put(best, digit);
      if self.solve() { return true; }
      self.cells[best] = 0; self.put(best, digit);
    }
    false
  }
}
fn main() {
  let (mut tries, mut solved, mut sum) = (0, 0, 0u64);
  for round in 0..120i32 { for p in 0..4 {
    let mut b = Board { rows: [0; 9], columns: [0; 9], squares: [0; 9], cells: [0; 81], tries: 0 };
    let text = PUZZLES[p].as_bytes();
    for i in 0..81 {
      let from = if round & 1 != 0 { 80 - i } else { i }; let mut digit = (text[from] - b'0') as i32;
      if digit != 0 { digit = (digit + round) % 9 + 1; }
      b.cells[i] = digit as u8; if digit != 0 { b.put(i, digit - 1); }
    }
    solved += b.solve() as i64; tries += b.tries;
    for i in 0..81 { sum = sum.wrapping_mul(31).wrapping_add(b.cells[i] as u64); }
  } }
  println!("{} {} {}", solved, tries, sum);
}
