const N: usize = 1000000;
#[derive(Clone, Copy)]
struct Item { key: u32, value: u32, weight: f32 }
fn next(seed: &mut u32) -> u32 { *seed = seed.wrapping_mul(1664525).wrapping_add(1013904223); *seed >> 8 }
fn sort(a: &mut [Item], b: &mut [Item]) {
  let n = a.len();
  if n <= 12 {
    for i in 1..n {
      let x = a[i]; let mut j = i;
      while j > 0 && x.key < a[j - 1].key { a[j] = a[j - 1]; j -= 1; }
      a[j] = x;
    }
    return;
  }
  let half = n / 2;
  sort(&mut a[..half], b); sort(&mut a[half..], b);
  if a[half - 1].key <= a[half].key { return; }
  b[..half].copy_from_slice(&a[..half]);
  let mut i = 0; let mut j = half; let mut k = 0;
  while i < half && j < n { if a[j].key < b[i].key { a[k] = a[j]; j += 1; } else { a[k] = b[i]; i += 1; } k += 1; }
  while i < half { a[k] = b[i]; k += 1; i += 1; }
}
fn main() {
  let mut seed = 12345u32; let mut sum = 0u64;
  let mut items = vec![Item { key: 0, value: 0, weight: 0.0 }; N]; let mut other = items.clone();
  for _ in 0..4 {
    for i in 0..N { items[i] = Item { key: next(&mut seed) % 100000, value: i as u32, weight: (i & 255) as f32 }; }
    sort(&mut items, &mut other);
    for x in &items { sum = sum.wrapping_mul(31).wrapping_add(x.key as u64 * 7 + x.value as u64 + x.weight as u64); }
  }
  println!("{}", sum);
}
