const N: usize = 300000;
fn next(seed: &mut u32) -> u32 { *seed = seed.wrapping_mul(1664525).wrapping_add(1013904223); *seed >> 8 }
fn main() {
  let mut sizes = vec![0i32; N]; let mut ends = vec![0i32; N + 1]; let mut cost = vec![0i32; N + 1]; let mut breaks = vec![0i32; N + 1]; let mut seed = 12345u32;
  for i in 0..N { sizes[i] = 1 + (next(&mut seed) % 6 + next(&mut seed) % 5) as i32; if i % 97 == 96 { sizes[i] = -sizes[i]; } }
  let mut sum = 0u64; let mut lines = 0i64;
  let mut width = 60;
  while width < 140 {
    let mut first = 0;
    while first < N {
      let mut last = first;
      while last < N && sizes[last] > 0 { last += 1; }
      if last < N { last += 1; }
      let count = last - first;
      cost[0] = 0; ends[0] = 0;
      for i in 1..=count {
        ends[i] = ends[i - 1] + sizes[first + i - 1].abs() + 1;
        let mut best = i32::MAX; let mut from = 0;
        for j in (0..i).rev() {
          let empty = width - (ends[i] - ends[j] - 1);
          if empty < 0 { break; }
          let total = cost[j] + if i == count { 0 } else { empty * empty };
          if total < best { best = total; from = j as i32; }
        }
        cost[i] = best; breaks[i] = from;
      }
      let mut i = count;
      while i > 0 { lines += 1; i = breaks[i] as usize; }
      sum = sum.wrapping_mul(31).wrapping_add(cost[count] as u64);
      first = last;
    }
    width += 4;
  }
  println!("{} {}", lines, sum);
}
