const N: usize = 200000;
struct State { text: Vec<u8>, order: Vec<i32>, rank: Vec<i32>, next: Vec<i32>, counts: Vec<i32> }
struct Dice(u32);
impl Dice { fn next(&mut self) -> u32 { self.0 = self.0.wrapping_mul(1664525).wrapping_add(1013904223); self.0 >> 8 } }
fn build(s: &mut State) {
    let mut kinds = 256usize;
    for i in 0..kinds { s.counts[i] = 0; }
    for i in 0..N { s.rank[i] = s.text[i] as i32; s.counts[s.text[i] as usize] += 1; }
    for i in 1..kinds { s.counts[i] += s.counts[i - 1]; }
    for i in (0..N).rev() { let c = s.rank[i] as usize; s.counts[c] -= 1; let p = s.counts[c] as usize; s.order[p] = i as i32; }
    let mut k = 1usize;
    while k < N {
        let mut made = 0usize;
        for i in N - k..N { s.next[made] = i as i32; made += 1; }
        for i in 0..N { if s.order[i] >= k as i32 { s.next[made] = s.order[i] - k as i32; made += 1; } }
        for i in 0..kinds { s.counts[i] = 0; }
        for i in 0..N { s.counts[s.rank[i] as usize] += 1; }
        for i in 1..kinds { s.counts[i] += s.counts[i - 1]; }
        for i in (0..N).rev() {
            let c = s.rank[s.next[i] as usize] as usize;
            s.counts[c] -= 1;
            let p = s.counts[c] as usize;
            s.order[p] = s.next[i];
        }
        s.next[s.order[0] as usize] = 0;
        let mut last = 0i32;
        for i in 1..N {
            let (a, b) = (s.order[i - 1] as usize, s.order[i] as usize);
            let x = if a + k < N { s.rank[a + k] } else { -1 };
            let y = if b + k < N { s.rank[b + k] } else { -1 };
            if s.rank[a] != s.rank[b] || x != y { last += 1; }
            s.next[b] = last;
        }
        for i in 0..N { s.rank[i] = s.next[i]; }
        kinds = last as usize + 1;
        if kinds == N { break; }
        k *= 2;
    }
}
fn main() {
    let mut s = State { text: vec![0; N], order: vec![0; N], rank: vec![0; N], next: vec![0; N], counts: vec![0; N + 256] };
    let mut d = Dice(12345);
    let mut sum = 0u64;
    for _ in 0..12 {
        for i in 0..N {
            s.text[i] = if i >= 1000 && d.next() % 50 != 0 { s.text[i - 1000 + (d.next() % 2) as usize] } else { b'a' + (d.next() % 4) as u8 };
        }
        build(&mut s);
        let (mut common, mut size) = (0i64, 0usize);
        for i in 0..N {
            if s.rank[i] == 0 { size = 0; continue; }
            let other = s.order[s.rank[i] as usize - 1] as usize;
            while i + size < N && other + size < N && s.text[i + size] == s.text[other + size] { size += 1; }
            common += size as i64;
            if size > 0 { size -= 1; }
        }
        sum = sum.wrapping_mul(31).wrapping_add(common as u64).wrapping_add(s.order[N / 2] as u64);
    }
    println!("{}", sum);
}
