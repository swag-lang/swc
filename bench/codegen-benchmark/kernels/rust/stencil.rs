const N: usize = 1024;
fn main() {
  let mut now = vec![[0f32; N]; N]; let mut after = vec![[0f32; N]; N];
  now[N / 2][N / 2] = 1000.0; now[N / 3][N / 4] = 500.0;
  let mut before = now.clone();
  for _ in 0..300 {
    for y in 1..N - 1 {
      for x in 1..N - 1 {
        let sum = now[y - 1][x] + now[y + 1][x] + now[y][x - 1] + now[y][x + 1] - 4.0 * now[y][x];
        after[y][x] = (2.0 * now[y][x] - before[y][x] + 0.25 * sum) * 0.999;
      }
    }
    before.copy_from_slice(&now);
    now.copy_from_slice(&after);
  }
  let mut total = 0f64;
  for y in 0..N { for x in 0..N { total += (now[y][x] * now[y][x]) as f64; } }
  println!("{}", (total * 100.0) as i64);
}
