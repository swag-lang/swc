const N:usize=100_000_000;
fn main(){ let mut f=vec![0u8;N+1]; let mut count=0u64;
  let mut i=2usize; while i<=N { if f[i]==0 { count+=1; let mut j=i*i; while j<=N { f[j]=1; j+=i; } } i+=1; }
  println!("{}",count); }
