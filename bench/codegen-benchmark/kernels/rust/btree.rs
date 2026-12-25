const M: usize = 31;
struct Node { count: usize, leaf: bool, keys: [u32; M], values: [u32; M], kids: [u32; M + 1] }
struct Tree { nodes: Vec<Node>, root: usize }
fn next(seed: &mut u32) -> u32 { *seed = seed.wrapping_mul(1664525).wrapping_add(1013904223); *seed >> 8 }
impl Node {
  fn place(&self, key: u32) -> usize {
    let (mut low, mut high) = (0, self.count);
    while low < high { let mid = (low + high) / 2; if self.keys[mid] < key { low = mid + 1 } else { high = mid } }
    low
  }
}
impl Tree {
  fn make(&mut self, leaf: bool) -> usize { self.nodes.push(Node { count: 0, leaf, keys: [0; M], values: [0; M], kids: [0; M + 1] }); self.nodes.len() - 1 }
  fn split(&mut self, n: usize, at: usize) {
    let l = self.nodes[n].kids[at] as usize; let leaf = self.nodes[l].leaf; let r = self.make(leaf);
    let (a, b) = self.nodes.split_at_mut(r); let left = &mut a[l]; let right = &mut b[0]; let half = M / 2;
    right.count = M - half - 1; let c = right.count;
    right.keys[..c].copy_from_slice(&left.keys[half + 1..]); right.values[..c].copy_from_slice(&left.values[half + 1..]);
    if !leaf { right.kids[..c + 1].copy_from_slice(&left.kids[half + 1..]); }
    left.count = half; let (key, value) = (left.keys[half], left.values[half]);
    let n = &mut a[n]; let mut i = n.count;
    while i > at { n.keys[i] = n.keys[i - 1]; n.values[i] = n.values[i - 1]; n.kids[i + 1] = n.kids[i]; i -= 1; }
    n.keys[at] = key; n.values[at] = value; n.kids[at + 1] = r as u32; n.count += 1;
  }
  fn insert(&mut self, key: u32, value: u32) {
    if self.nodes[self.root].count == M { let top = self.make(false); self.nodes[top].kids[0] = self.root as u32; self.root = top; self.split(top, 0); }
    let mut at_node = self.root;
    loop {
      let n = &mut self.nodes[at_node]; let mut at = n.place(key);
      if at < n.count && n.keys[at] == key { n.values[at] = n.values[at].wrapping_add(value); return; }
      if n.leaf {
        let mut i = n.count;
        while i > at { n.keys[i] = n.keys[i - 1]; n.values[i] = n.values[i - 1]; i -= 1; }
        n.keys[at] = key; n.values[at] = value; n.count += 1; return;
      }
      let kid = n.kids[at] as usize;
      if self.nodes[kid].count == M {
        self.split(at_node, at); let n = &mut self.nodes[at_node];
        if n.keys[at] == key { n.values[at] = n.values[at].wrapping_add(value); return; }
        if n.keys[at] < key { at += 1; }
      }
      at_node = self.nodes[at_node].kids[at] as usize;
    }
  }
  fn find(&self, key: u32) -> Option<u32> {
    let mut n = &self.nodes[self.root];
    loop {
      let at = n.place(key);
      if at < n.count && n.keys[at] == key { return Some(n.values[at]); }
      if n.leaf { return None; }
      n = &self.nodes[n.kids[at] as usize];
    }
  }
  fn walk(&self, n: usize, mut sum: u64) -> u64 {
    let n = &self.nodes[n];
    for i in 0..n.count {
      if !n.leaf { sum = self.walk(n.kids[i] as usize, sum); }
      sum = sum.wrapping_mul(31).wrapping_add((n.keys[i] ^ n.values[i]) as u64);
    }
    if n.leaf { sum } else { self.walk(n.kids[n.count] as usize, sum) }
  }
}
fn main() {
  let mut seed = 12345u32; let mut t = Tree { nodes: Vec::new(), root: 0 }; t.make(true);
  for i in 0..1000000 { let k = next(&mut seed) % 2000000; t.insert(k, i); }
  let (mut found, mut sum) = (0u64, 0u64);
  for _ in 0..1000000 { if let Some(v) = t.find(next(&mut seed) % 2000000) { found += 1; sum += v as u64; } }
  for _ in 0..10 { sum = t.walk(t.root, sum); }
  println!("{} {} {}", t.nodes.len(), found, sum);
}
