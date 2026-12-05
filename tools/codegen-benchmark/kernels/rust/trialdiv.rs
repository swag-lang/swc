fn main(){ let mut count=0u64; for n in 2..1_500_000u64 { let mut prime=true; let mut d=2u64; while d*d<=n { if n%d==0 {prime=false;break;} d+=1; } if prime {count+=1;} } println!("{}",count); }
