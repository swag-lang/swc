const N: usize = 8_000_000;
#[derive(Clone, Copy)] struct Word { at: u32, size: u32 }
fn letter(c: u8) -> bool { (c >= b'a' && c <= b'z') || (c >= b'A' && c <= b'Z') }
fn lower(c: u8) -> u8 { if c >= b'A' && c <= b'Z' { c + 32 } else { c } }
fn compare(text: &[u8], a: Word, b: Word) -> i32 {
  for i in 0..a.size.min(b.size) { let d = lower(text[(a.at + i) as usize]) as i32 - lower(text[(b.at + i) as usize]) as i32; if d != 0 { return d; } }
  a.size as i32 - b.size as i32
}
fn sort(text: &[u8], words: &mut [Word], mut lo: isize, mut hi: isize) {
  while lo < hi {
    let p = words[((lo + hi) >> 1) as usize]; let (mut i, mut j) = (lo, hi);
    while i <= j { while compare(text, words[i as usize], p) < 0 { i += 1; } while compare(text, words[j as usize], p) > 0 { j -= 1; } if i <= j { words.swap(i as usize, j as usize); i += 1; j -= 1; } }
    if j - lo < hi - i { sort(text, words, lo, j); lo = i; } else { sort(text, words, i, hi); hi = j; }
  }
}
fn main() {
  let mut text = vec![0u8; N]; let mut seed = 12345u32;
  for i in 0..N { seed = seed.wrapping_mul(1664525).wrapping_add(1013904223); let v = (seed >> 8) % 128; text[i] = if v < 100 { b'a' + (v % 5 * (v % 3 + 1)) as u8 } else if v < 110 { b'A' + (v % 12) as u8 } else if v < 125 { b' ' } else { b'.' }; }
  let mut words = vec![Word { at: 0, size: 0 }; 2_000_000]; let (mut count, mut i) = (0usize, 0usize);
  while i < N { while i < N && !letter(text[i]) { i += 1; } let at = i; while i < N && letter(text[i]) { i += 1; } if i > at { words[count] = Word { at: at as u32, size: (i - at) as u32 }; count += 1; } }
  sort(&text, &mut words, 0, count as isize - 1);
  let (mut kinds, mut most, mut run, mut sum) = (0i64, 0i64, 0i64, 0u64);
  for k in 0..count { run = if k > 0 && compare(&text, words[k - 1], words[k]) == 0 { run + 1 } else { 1 }; kinds += (run == 1) as i64; most = most.max(run); sum += words[k].size as u64 * (k & 1023) as u64; }
  println!("{} {} {} {}", count, kinds, most, sum);
}
