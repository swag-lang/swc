const KEYS: usize = 200000;
#[derive(Clone, Copy)] struct Node { key: u32, rank: u32, left: u32, right: u32 }
struct Tree { nodes: Vec<Node>, used: u32, seed: u32 }
impl Tree {
  fn next(&mut self) -> u32 { self.seed = self.seed.wrapping_mul(1664525).wrapping_add(1013904223); self.seed >> 8 }
  fn insert(&mut self, at: u32, key: u32) -> u32 {
    if at == 0 { self.used += 1; let rank = self.next(); self.nodes[self.used as usize] = Node { key, rank, left: 0, right: 0 }; return self.used; }
    let n = at as usize;
    if key < self.nodes[n].key {
      let l = self.insert(self.nodes[n].left, key); self.nodes[n].left = l;
      if self.nodes[l as usize].rank > self.nodes[n].rank { self.nodes[n].left = self.nodes[l as usize].right; self.nodes[l as usize].right = at; return l; }
    } else if key > self.nodes[n].key {
      let r = self.insert(self.nodes[n].right, key); self.nodes[n].right = r;
      if self.nodes[r as usize].rank > self.nodes[n].rank { self.nodes[n].right = self.nodes[r as usize].left; self.nodes[r as usize].left = at; return r; }
    }
    at
  }
  fn merge(&mut self, a: u32, b: u32) -> u32 {
    if a == 0 { return b; }
    if b == 0 { return a; }
    let (x, y) = (a as usize, b as usize);
    if self.nodes[x].rank > self.nodes[y].rank { let r = self.merge(self.nodes[x].right, b); self.nodes[x].right = r; return a; }
    let l = self.merge(a, self.nodes[y].left); self.nodes[y].left = l; b
  }
  fn erase(&mut self, at: u32, key: u32) -> u32 {
    if at == 0 { return 0; }
    let n = self.nodes[at as usize];
    if key == n.key { return self.merge(n.left, n.right); }
    if key < n.key { let l = self.erase(n.left, key); self.nodes[at as usize].left = l; } else { let r = self.erase(n.right, key); self.nodes[at as usize].right = r; }
    at
  }
  fn has(&self, mut at: u32, key: u32) -> bool {
    while at != 0 && self.nodes[at as usize].key != key { let n = &self.nodes[at as usize]; at = if key < n.key { n.left } else { n.right }; }
    at != 0
  }
  fn walk(&self, at: u32, h: u64) -> u64 {
    if at == 0 { return h; }
    let n = &self.nodes[at as usize]; self.walk(n.right, self.walk(n.left, h).wrapping_mul(31).wrapping_add(n.key as u64))
  }
}
fn main() {
  let mut t = Tree { nodes: vec![Node { key: 0, rank: 0, left: 0, right: 0 }; KEYS + 1], used: 0, seed: 12345 }; let (mut root, mut found) = (0, 0);
  for _ in 0..KEYS { let key = t.next() % 400000; root = t.insert(root, key); }
  for _ in 0..1000000 { let key = t.next() % 400000; found += t.has(root, key) as i64; }
  for _ in 0..KEYS { let key = t.next() % 400000; root = t.erase(root, key); }
  println!("{} {} {}", t.used, found, t.walk(root, 0));
}
