const N: usize = 200000;
const ROUNDS: usize = 6;
#[derive(Clone, Copy)]
struct P { x: f64, y: f64 }
struct Dice(u32);
impl Dice {
    fn next(&mut self) -> u32 { self.0 = self.0.wrapping_mul(1664525).wrapping_add(1013904223); self.0 >> 8 }
    fn coordinate(&mut self) -> f64 { (self.next() % 200001) as i32 as f64 - 100000.0 }
}
fn before(a: P, b: P) -> bool { a.x < b.x || (a.x == b.x && a.y < b.y) }
fn turn(o: P, a: P, b: P) -> f64 { (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x) }
fn sift(p: &mut [P], mut from: usize, size: usize) {
    let held = p[from];
    loop {
        let mut kid = from * 2 + 1;
        if kid >= size { break; }
        if kid + 1 < size && before(p[kid], p[kid + 1]) { kid += 1; }
        if !before(held, p[kid]) { break; }
        p[from] = p[kid];
        from = kid;
    }
    p[from] = held;
}
fn main() {
    let mut points = vec![P { x: 0.0, y: 0.0 }; N];
    let mut hull = vec![P { x: 0.0, y: 0.0 }; N + 1];
    let mut d = Dice(12345);
    let (mut area, mut corners) = (0.0f64, 0i64);
    for _ in 0..ROUNDS {
        for i in 0..N {
            points[i] = loop { let x = d.coordinate(); let y = d.coordinate(); if x * x + y * y <= 1e10 { break P { x, y }; } };
        }
        for i in (0..N / 2).rev() { sift(&mut points, i, N); }
        for i in (1..N).rev() { points.swap(0, i); sift(&mut points, 0, i); }
        let mut size = 0usize;
        for i in 0..N {
            while size >= 2 && turn(hull[size - 2], hull[size - 1], points[i]) <= 0.0 { size -= 1; }
            hull[size] = points[i]; size += 1;
        }
        let low = size + 1;
        for i in (0..N - 1).rev() {
            while size >= low && turn(hull[size - 2], hull[size - 1], points[i]) <= 0.0 { size -= 1; }
            hull[size] = points[i]; size += 1;
        }
        for k in 0..size - 1 { area += hull[k].x * hull[k + 1].y - hull[k + 1].x * hull[k].y; }
        corners += size as i64 - 1;
    }
    println!("{} {:.0}", corners, area / 2e6);
}
