const N:usize=16384;
fn main(){ let mut a=vec![0i32;N]; let mut b=vec![0u32;N];
  for i in 0..N { a[i]=(((i as u64)*2654435761%1000003) as u32 as i32).wrapping_sub(500000); b[i]=((i as u64)*40503%65521) as u32; }
  let mut s:u64=0;
  for r in 0..20000usize {
    let mut sum:u32=0; let mut lo=a[0]; let mut hi=a[0]; let mut top:u32=0; let k=(s&0xFFFF) as i32; let ku=(s>>16) as u32&0xFFFF;
    for i in 0..N { let v=a[i]^k; sum=sum.wrapping_add(v as u32); if v<lo {lo=v;} if v>hi {hi=v;} let u=b[i]^ku; if u>top {top=u;} }
    s+=sum as u64+(lo as u32) as u64+(hi as u32) as u64+top as u64; a[r&63]=r as i32; }
  println!("{}",s); }
