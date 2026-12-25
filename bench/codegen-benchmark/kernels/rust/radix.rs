const N: usize = 4000000;
#[derive(Clone, Copy, Default)] struct Item { key: u32, value: u32 }
fn next(seed: &mut u32) -> u32 { *seed = seed.wrapping_mul(1664525).wrapping_add(1013904223); *seed >> 8 }
fn sort(items: &mut Vec<Item>, spare: &mut Vec<Item>) {
  let mut counts = [[0u32; 256]; 4];
  for it in items.iter() { for p in 0..4 { counts[p][((it.key >> (p * 8)) & 255) as usize] += 1; } }
  for p in 0..4 {
    let mut sum = 0;
    for d in 0..256 { let c = counts[p][d]; counts[p][d] = sum; sum += c; }
    for it in items.iter() { let d = ((it.key >> (p * 8)) & 255) as usize; spare[counts[p][d] as usize] = *it; counts[p][d] += 1; }
    std::mem::swap(items, spare);
  }
}
fn main() {
  let mut seed = 12345u32; let mut items = vec![Item::default(); N]; let mut spare = vec![Item::default(); N]; let mut sum = 0u64;
  for _ in 0..5 {
    for i in 0..N { let high = next(&mut seed); items[i] = Item { key: high << 12 ^ next(&mut seed), value: i as u32 }; }
    sort(&mut items, &mut spare);
    for it in items.iter() { sum = sum.wrapping_mul(31).wrapping_add((it.key ^ it.value) as u64); }
  }
  println!("{}", sum);
}
