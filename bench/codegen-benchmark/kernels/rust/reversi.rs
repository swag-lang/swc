const INNER: u64 = 0x7E7E7E7E7E7E7E7E;
const STEPS: [u32; 4] = [1, 8, 7, 9];
fn moves_of(own: u64, other: u64) -> u64 {
  let mut result = 0;
  for s in STEPS {
    let mask = if s == 8 { other } else { other & INNER };
    let mut up = mask & (own << s); let mut down = mask & (own >> s);
    for _ in 0..5 { up |= mask & (up << s); down |= mask & (down >> s); }
    result |= (up << s) | (down >> s);
  }
  result & !(own | other)
}
fn flips_of(own: u64, other: u64, place: u32) -> u64 {
  let stone = 1u64 << place; let mut result = 0;
  for s in STEPS {
    let mask = if s == 8 { other } else { other & INNER };
    let mut row = 0; let mut at = (stone << s) & mask;
    while at != 0 { row |= at; at <<= s; if at & own != 0 { result |= row; break; } at &= mask; }
    row = 0; at = (stone >> s) & mask;
    while at != 0 { row |= at; at >>= s; if at & own != 0 { result |= row; break; } at &= mask; }
  }
  result
}
fn count(bits: u64) -> i32 { bits.count_ones() as i32 }
fn value_of(own: u64, other: u64) -> i32 {
  const CORNERS: u64 = 0x8100000000000081;
  let mut r = count(moves_of(own, other)) - count(moves_of(other, own));
  r += 8 * (count(own & CORNERS) - count(other & CORNERS));
  r * 4 + count(own) - count(other)
}
fn search(nodes: &mut i64, own: u64, other: u64, depth: i32, mut alpha: i32, beta: i32, passed: bool) -> i32 {
  *nodes += 1;
  if depth == 0 { return value_of(own, other); }
  let mut moves = moves_of(own, other);
  if moves == 0 {
    if passed { return 1000 * (count(own) - count(other)); }
    return -search(nodes, other, own, depth - 1, -beta, -alpha, true);
  }
  while moves != 0 {
    let place = moves.trailing_zeros();
    moves &= moves - 1;
    let flips = flips_of(own, other, place);
    let score = -search(nodes, other ^ flips, own ^ flips ^ (1 << place), depth - 1, -beta, -alpha, false);
    if score > alpha { alpha = score; if alpha >= beta { break; } }
  }
  alpha
}
fn main() {
  let (mut own, mut other) = (0x0000000810000000u64, 0x0000001008000000u64);
  let mut seed = 12345u32; let mut sum = 0i64; let mut nodes = 0i64;
  for _ in 0..24 {
    let mut moves = moves_of(own, other);
    if moves == 0 { std::mem::swap(&mut own, &mut other); continue; }
    let score = search(&mut nodes, own, other, 7, -100000, 100000, false);
    sum = sum.wrapping_mul(31).wrapping_add(score as i64);
    seed = seed.wrapping_mul(1664525).wrapping_add(1013904223);
    for _ in 0..(seed >> 8) % moves.count_ones() { moves &= moves - 1; }
    let place = moves.trailing_zeros();
    let flips = flips_of(own, other, place);
    let next = own ^ flips ^ (1 << place);
    own = other ^ flips; other = next;
  }
  println!("{} {}", nodes, sum);
}
