const SLOTS: usize = 1 << 20;
#[derive(Clone, Copy)] struct Entry { key: u64, value: u64 }
struct Map { entries: Vec<Entry>, used: i64 }
fn home(key: u64) -> usize { (key.wrapping_mul(0x9E3779B97F4A7C15) >> 44) as usize }
impl Map {
  // Zero is not a key.
  fn find(&self, key: u64) -> usize { let mut i = home(key); while self.entries[i].key != 0 && self.entries[i].key != key { i = (i + 1) & (SLOTS - 1); } i }
  fn add(&mut self, key: u64, value: u64) { let i = self.find(key); let e = &mut self.entries[i]; if e.key == 0 { e.key = key; e.value = 0; self.used += 1; } e.value = e.value.wrapping_add(value); }
  fn erase(&mut self, key: u64) -> bool {
    let mut i = self.find(key); if self.entries[i].key == 0 { return false; }
    let mut hole = i;
    loop {
      i = (i + 1) & (SLOTS - 1); if self.entries[i].key == 0 { break; }
      let h = home(self.entries[i].key);
      if i.wrapping_sub(h) & (SLOTS - 1) >= i.wrapping_sub(hole) & (SLOTS - 1) { self.entries[hole] = self.entries[i]; hole = i; }
    }
    self.entries[hole].key = 0; self.used -= 1; true
  }
}
fn main() {
  let mut map = Map { entries: vec![Entry { key: 0, value: 0 }; SLOTS], used: 0 };
  let mut s = 88172645463325252u64; let (mut sum, mut hits, mut gone) = (0u64, 0i64, 0i64);
  for i in 0..12_000_000u64 {
    s ^= s << 13; s ^= s >> 7; s ^= s << 17;
    let key = (s >> 20) % 1000000 + 1; let what = s & 7;
    if what < 3 { map.add(key, s & 255); }
    else if what < 7 { let e = map.entries[map.find(key)]; if e.key != 0 { hits += 1; sum = sum.wrapping_add(e.value.wrapping_mul(i)); } }
    else { gone += map.erase(key) as i64; }
  }
  println!("{} {} {} {}", map.used, hits, gone, sum);
}
