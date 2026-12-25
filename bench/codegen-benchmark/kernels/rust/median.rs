const W: usize = 2000; const H: usize = 1500;
fn next(seed: &mut u32) -> u32 { *seed = seed.wrapping_mul(1664525).wrapping_add(1013904223); *seed >> 8 }
fn order(a: &mut u8, b: &mut u8) { let t = (*a).min(*b); *b = (*a).max(*b); *a = t; }
fn main() {
  let mut seed = 12345u32; let mut image = vec![[0u8; W]; H]; let mut out = vec![[0u8; W]; H];
  for y in 0..H { for x in 0..W { image[y][x] = if next(&mut seed) % 8 == 0 { next(&mut seed) as u8 } else { ((x + y) / 4) as u8 }; } }
  for _ in 0..20 {
    for y in 1..H - 1 {
      let (p, q, r) = (&image[y - 1], &image[y], &image[y + 1]); let o = &mut out[y];
      for x in 1..W - 1 {
        let (mut a, mut b, mut c) = (p[x - 1], p[x], p[x + 1]);
        let (mut d, mut e, mut f) = (q[x - 1], q[x], q[x + 1]);
        let (mut g, mut h, mut i) = (r[x - 1], r[x], r[x + 1]);
        order(&mut a, &mut b); order(&mut b, &mut c); order(&mut a, &mut b);
        order(&mut d, &mut e); order(&mut e, &mut f); order(&mut d, &mut e);
        order(&mut g, &mut h); order(&mut h, &mut i); order(&mut g, &mut h);
        let mut most = a.max(d).max(g); let mut least = c.min(f).min(i);
        order(&mut b, &mut e); e = e.min(h); e = b.max(e);
        order(&mut most, &mut least); e = e.min(least);
        o[x] = most.max(e);
      }
    }
    for y in 1..H - 1 { image[y][1..W - 1].copy_from_slice(&out[y][1..W - 1]); }
  }
  let mut sum = 0u64;
  for row in &image { for &x in row { sum = sum.wrapping_mul(31).wrapping_add(x as u64); } }
  println!("{}", sum);
}
