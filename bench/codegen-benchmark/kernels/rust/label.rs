const W: usize = 1024;
const H: usize = 1024;
fn next(seed: &mut u32) -> u32 { *seed = seed.wrapping_mul(1664525).wrapping_add(1013904223); *seed >> 8 }
fn find(parents: &mut [i32], mut x: i32) -> i32 {
  while parents[x as usize] != x { parents[x as usize] = parents[parents[x as usize] as usize]; x = parents[x as usize]; }
  x
}
fn main() {
  let mut image = vec![[0u8; W]; H]; let mut labels = vec![[0i32; W]; H];
  let mut parents = vec![0i32; W * H / 2 + 2]; let mut sizes = vec![0i32; W * H / 2 + 2];
  let mut seed = 12345u32; let mut sum = 0u64;
  for round in 0..12 {
    for y in 0..H { for x in 0..W { image[y][x] = (next(&mut seed) % 100 < 47 + round % 6) as u8; } }
    for y in 1..H - 1 { for x in 1..W - 1 {
      let mut n = 0;
      for j in 0..3 { for i in 0..3 { n += (image[y + j - 1][x + i - 1] & 1) as i32; } }
      image[y][x] |= ((n >= 5) as u8) << 1;
    } }
    let mut count = 1i32;
    for y in 1..H - 1 { for x in 1..W - 1 {
      labels[y][x] = 0;
      if image[y][x] & 2 == 0 { continue; }
      let up = labels[y - 1][x]; let left = labels[y][x - 1];
      if up != 0 && left != 0 {
        let a = find(&mut parents, up); let b = find(&mut parents, left);
        if a < b { parents[b as usize] = a; } else { parents[a as usize] = b; }
        labels[y][x] = if a < b { a } else { b };
      } else if up != 0 || left != 0 { labels[y][x] = if up != 0 { up } else { left }; }
      else { parents[count as usize] = count; labels[y][x] = count; count += 1; }
    } }
    sizes.fill(0);
    for y in 1..H - 1 { for x in 1..W - 1 { if labels[y][x] != 0 { sizes[find(&mut parents, labels[y][x]) as usize] += 1; } } }
    let mut areas = 0i32; let mut largest = 0i32;
    for i in 1..count as usize { if sizes[i] != 0 { areas += 1; if sizes[i] > largest { largest = sizes[i]; } } }
    sum = sum.wrapping_mul(31).wrapping_add(areas as u64 * 1000003 + largest as u64);
  }
  println!("{}", sum);
}
