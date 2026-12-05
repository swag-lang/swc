const N:usize=200_000_000;
fn main(){ let mut b=vec![0u8;N]; let mut s:u32=1; for i in 0..N { s=s.wrapping_mul(1664525).wrapping_add(1013904223); b[i]=(s>>24) as u8; }
  let mut h:u64=1469598103934665603; for _ in 0..3 { for i in 0..N { h^=b[i] as u64; h=h.wrapping_mul(1099511628211); } } println!("{}",h); }
