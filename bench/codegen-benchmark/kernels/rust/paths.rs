const SIDE: usize = 1024; const CELLS: usize = SIDE * SIDE;
// The heap holds the distance in the high half, the cell in the low one.
struct Search { cost: Vec<u8>, best: Vec<u32>, heap: Vec<u64>, count: usize }
impl Search {
  fn push(&mut self, v: u64) {
    let mut i = self.count; self.count += 1;
    while i > 0 { let up = (i - 1) >> 1; if self.heap[up] <= v { break; } self.heap[i] = self.heap[up]; i = up; }
    self.heap[i] = v;
  }
  fn pop(&mut self) -> u64 {
    let top = self.heap[0]; self.count -= 1; let v = self.heap[self.count]; let mut i = 0;
    loop {
      let mut k = 2 * i + 1; if k >= self.count { break; }
      if k + 1 < self.count && self.heap[k + 1] < self.heap[k] { k += 1; }
      if self.heap[k] >= v { break; }
      self.heap[i] = self.heap[k]; i = k;
    }
    self.heap[i] = v; top
  }
  fn visit(&mut self, cell: usize, from: u32) { if self.cost[cell] == 0 { return; } let d = from + self.cost[cell] as u32; if d < self.best[cell] { self.best[cell] = d; self.push((d as u64) << 32 | cell as u64); } }
  fn run(&mut self, start: usize, goal: usize) -> u32 {
    self.best.fill(0xFFFFFFFF); self.count = 0; self.best[start] = 0; self.push(start as u64);
    while self.count > 0 {
      let v = self.pop(); let d = (v >> 32) as u32; let cell = (v & 0xFFFFFFFF) as usize;
      if cell == goal { return d; }
      if d > self.best[cell] { continue; }
      let x = cell & (SIDE - 1);
      if x > 0 { self.visit(cell - 1, d); }
      if x < SIDE - 1 { self.visit(cell + 1, d); }
      if cell >= SIDE { self.visit(cell - SIDE, d); }
      if cell < CELLS - SIDE { self.visit(cell + SIDE, d); }
    }
    0
  }
}
fn main() {
  let mut s = Search { cost: vec![0; CELLS], best: vec![0; CELLS], heap: vec![0; 4 * CELLS], count: 0 };
  let mut r = 7u32; for i in 0..CELLS { r = r.wrapping_mul(1664525).wrapping_add(1013904223); let v = r >> 16; s.cost[i] = if v % 4 == 0 { 0 } else { (1 + v % 9) as u8 }; }
  let mut sum = 0u64; let mut found = 0;
  for i in 0..8 { let start = 517 * SIDE + 13 + i * 40; let goal = (60 + i * 110) * SIDE + 990 - i * 7; s.cost[start] = 1; s.cost[goal] = 1; let d = s.run(start, goal); sum = sum.wrapping_mul(31).wrapping_add(d as u64); found += (d != 0) as i32; }
  println!("{} {}", sum, found);
}
