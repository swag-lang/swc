const ITEMS: usize = 1500; const ROOM: usize = 100000;
fn next(seed: &mut u32) -> u32 { *seed = seed.wrapping_mul(1664525).wrapping_add(1013904223); *seed >> 8 }
fn main() {
  let mut seed = 12345u32; let mut best = vec![0i32; ROOM + 1]; let mut weight = [0usize; ITEMS]; let mut value = [0i32; ITEMS];
  for i in 0..ITEMS { weight[i] = (next(&mut seed) % 400) as usize + 20; value[i] = weight[i] as i32 * 3 + (next(&mut seed) % 200) as i32; }
  for i in 0..ITEMS {
    for room in (weight[i]..ROOM + 1).rev() {
      let with = best[room - weight[i]] + value[i];
      if with > best[room] { best[room] = with; }
    }
  }
  let mut sum = 0u64;
  for i in 0..ROOM + 1 { sum = sum.wrapping_mul(31).wrapping_add(best[i] as u64); }
  println!("{} {}", best[ROOM], sum);
}
