fn main(){ let mut best=0u64; let mut bestn=0u64;
  for n in 1..6_000_000u64 { let mut x=n; let mut s=0u64; while x!=1 { x= if x&1==1 {3*x+1} else {x>>1}; s+=1; } if s>best {best=s;bestn=n;} }
  println!("{} {}",bestn,best); }
