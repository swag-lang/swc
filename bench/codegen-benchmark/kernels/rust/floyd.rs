const N: usize = 900;
fn next(seed: &mut u32) -> u32 { *seed = seed.wrapping_mul(1664525).wrapping_add(1013904223); *seed >> 8 }
fn main() {
  let mut seed = 12345u32; let mut dist = vec![[0i32; N]; N];
  for i in 0..N { for j in 0..N { dist[i][j] = if i == j { 0 } else if next(&mut seed) % 16 == 0 { (1 + next(&mut seed) % 1000) as i32 } else { 1000000 }; } }
  for k in 0..N {
    for i in 0..N {
      let d = dist[i][k];
      if d == 1000000 { continue; }
      for j in 0..N { if d + dist[k][j] < dist[i][j] { dist[i][j] = d + dist[k][j]; } }
    }
  }
  let mut sum = 0i64; let mut most = 0;
  for i in 0..N { for j in 0..N { sum += dist[i][j] as i64; if dist[i][j] > most { most = dist[i][j]; } } }
  println!("{} {}", sum, most);
}
