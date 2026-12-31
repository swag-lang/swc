fn fib(n:i64,path:u64)->i64{ if n<2 {n+((path>>7)&1) as i64} else {fib(n-1,path.wrapping_mul(31).wrapping_add(1))+fib(n-2,path.wrapping_mul(31).wrapping_add(2))} }
fn main(){ println!("{}",fib(41+std::env::args().count() as i64,0)); }
