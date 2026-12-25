fn next(seed: &mut u32) -> u32 { *seed = seed.wrapping_mul(1664525).wrapping_add(1013904223); *seed >> 8 }
enum Node { Number(i64), X, Y, Add(Box<Node>, Box<Node>), Sub(Box<Node>, Box<Node>), Mul(Box<Node>, Box<Node>), Less(Box<Node>, Box<Node>), If(Box<Node>, Box<Node>, Box<Node>), Negate(Box<Node>) }
fn tree(depth: i32, seed: &mut u32, made: &mut i32) -> Box<Node> {
  *made += 1;
  let pick = next(seed) % 16;
  if depth == 0 { let value = (next(seed) % 100) as i64 - 50; return Box::new(if pick < 6 { Node::X } else if pick < 11 { Node::Y } else { Node::Number(value) }); }
  let a = tree(depth - 1, seed, made);
  if pick == 13 { return Box::new(Node::Negate(a)); }
  let b = tree(depth - 1, seed, made);
  if pick == 11 || pick == 12 { let c = tree(depth - 1, seed, made); return Box::new(Node::If(a, b, c)); }
  Box::new(if pick < 5 { Node::Add(a, b) } else if pick < 8 { Node::Sub(a, b) } else if pick < 11 { Node::Mul(a, b) } else { Node::Less(a, b) })
}
fn eval(n: &Node, x: i64, y: i64) -> i64 {
  match n {
    Node::Number(v) => *v, Node::X => x, Node::Y => y,
    Node::Add(a, b) => eval(a, x, y).wrapping_add(eval(b, x, y)),
    Node::Sub(a, b) => eval(a, x, y).wrapping_sub(eval(b, x, y)),
    Node::Mul(a, b) => eval(a, x, y).wrapping_mul(eval(b, x, y)) % 1000003,
    Node::Less(a, b) => (eval(a, x, y) < eval(b, x, y)) as i64,
    Node::If(a, b, c) => if eval(a, x, y) > 0 { eval(b, x, y) } else { eval(c, x, y) },
    Node::Negate(a) => eval(a, x, y).wrapping_neg(),
  }
}
fn main() {
  let mut seed = 12345u32; let mut made = 0; let root = tree(7, &mut seed, &mut made); let mut sum = 0u64;
  for y in 0..600i64 { for x in 0..600i64 { sum = sum.wrapping_mul(31).wrapping_add(eval(&root, x - 300, y - 300) as u64); } }
  println!("{} {}", made, sum);
}
