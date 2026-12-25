fn place(all: u32, columns: u32, left: u32, right: u32) -> i64 {
  if columns == all { return 1; }
  let mut count = 0; let mut free = all & !(columns | left | right);
  while free != 0 { let bit = free & free.wrapping_neg(); count += place(all, columns | bit, (left | bit) << 1, (right | bit) >> 1); free &= free - 1; }
  count
}
fn main() { println!("{}", place((1u32 << (13 + std::env::args().count())) - 1, 0, 0, 0)); }
