const N: usize = 8000000;
fn next(seed: &mut u32) -> u32 { *seed = seed.wrapping_mul(1664525).wrapping_add(1013904223); *seed >> 8 }
fn highest(ranks: u32) -> u32 { if ranks != 0 { 31 - ranks.leading_zeros() } else { 0 } }
fn straight(ranks: u32) -> u32 { let all = ranks << 1 | ranks >> 12; highest((all & all >> 1 & all >> 2 & all >> 3 & all >> 4) << 4) }
fn top(mut ranks: u32, mut count: i32) -> u32 {
  let mut kept = 0;
  while count > 0 && ranks != 0 { let one = 1 << highest(ranks); kept |= one; ranks ^= one; count -= 1; }
  kept
}
fn value_of(cards: &[u8]) -> u32 {
  let mut suits = [0u32; 4]; let (mut once, mut twice, mut thrice, mut four) = (0u32, 0u32, 0u32, 0u32);
  for &card in cards {
    let bit = 1u32 << (card / 4);
    suits[(card % 4) as usize] |= bit;
    four |= thrice & bit; thrice |= twice & bit; twice |= once & bit; once |= bit;
  }
  for &suit in &suits {
    if suit.count_ones() >= 5 { let run = straight(suit); return if run != 0 { 8 << 26 | run } else { 5 << 26 | top(suit, 5) }; }
  }
  if four != 0 { return 7 << 26 | highest(four) << 13 | top(once & !four, 1); }
  let three = 1u32 << highest(thrice);
  if thrice != 0 && twice & !three != 0 { return 6 << 26 | highest(thrice) << 13 | highest(twice & !three); }
  let run = straight(once);
  if run != 0 { return 4 << 26 | run; }
  if thrice != 0 { return 3 << 26 | highest(thrice) << 13 | top(once & !three, 2); }
  let pairs = top(twice, 2);
  if pairs & pairs.wrapping_sub(1) != 0 { return 2 << 26 | pairs << 13 | top(once & !pairs, 1); }
  if twice != 0 { 1 << 26 | pairs << 13 | top(once & !pairs, 3) } else { top(once, 5) }
}
fn main() {
  let mut deck = [0u8; 52]; let mut kinds = [0i64; 9]; let mut wins = 0i64; let mut sum = 0u64; let mut last = 0u32; let mut seed = 12345u32;
  for i in 0..52 { deck[i] = i as u8; }
  for _ in 0..N {
    for i in 0..7 { let j = i + (next(&mut seed) % (52 - i as u32)) as usize; deck.swap(i, j); }
    let value = value_of(&deck[..7]);
    kinds[(value >> 26) as usize] += 1; wins += (value > last) as i64; sum = sum.wrapping_mul(31).wrapping_add(value as u64); last = value;
  }
  for k in kinds { print!("{} ", k); }
  println!("{} {}", wins, sum);
}
