const WORDS: usize = 200000;
const NODES: usize = 1200000;
#[derive(Clone, Copy)]
struct Node { next: [i32; 26], count: i32 }
struct Trie { nodes: Vec<Node>, made: i32 }
struct Dice(u32);
impl Dice {
    fn next(&mut self) -> u32 { self.0 = self.0.wrapping_mul(1664525).wrapping_add(1013904223); self.0 >> 8 }
    fn word(&mut self, into: &mut [u8; 16]) -> usize {
        let size = 2 + (self.next() % 6) as usize;
        for i in 0..size { into[i] = b'a' + ((self.next() % 26) * (self.next() % 26) / 26) as u8; }
        into[size] = 0;
        size
    }
}
impl Trie {
    fn add(&mut self, s: &[u8]) {
        let mut at = 0usize;
        for &c in s {
            let k = (c - b'a') as usize;
            if self.nodes[at].next[k] == 0 { self.nodes[at].next[k] = self.made; self.made += 1; }
            at = self.nodes[at].next[k] as usize;
        }
        self.nodes[at].count += 1;
    }
    fn find(&self, s: &[u8]) -> i32 {
        let mut at = 0usize;
        for &c in s { at = self.nodes[at].next[(c - b'a') as usize] as usize; if at == 0 { return 0; } }
        self.nodes[at].count
    }
    fn total(&self, at: i32, depth: i32) -> i64 {
        let n = &self.nodes[at as usize];
        let mut sum = n.count as i64 * depth as i64;
        for &i in &n.next { if i != 0 { sum += self.total(i, depth + 1); } }
        sum
    }
}
fn main() {
    let mut t = Trie { nodes: vec![Node { next: [0; 26], count: 0 }; NODES], made: 1 };
    let mut d = Dice(12345);
    let mut text = [0u8; 16];
    let (mut found, mut size) = (0i64, 0i64);
    for _ in 0..WORDS { let n = d.word(&mut text); size += n as i64; t.add(&text[..n]); }
    for _ in 0..WORDS * 8 { let n = d.word(&mut text); found += t.find(&text[..n]) as i64; }
    let mut sum = 0i64;
    for i in 0..4 { sum += t.total(0, i); }
    println!("{} {} {} {}", t.made, found, size, sum);
}
