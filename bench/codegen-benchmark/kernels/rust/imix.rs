const N:usize=16384;
fn main(){ let mut a=vec![0u32;N]; let mut b=vec![0u32;N]; let mut c=vec![0u32;N];
  for i in 0..N { a[i]=((i as u64)*2654435761%1000003) as u32; b[i]=((i as u64)*40503%65521) as u32; }
  let mut s:u64=0;
  for _ in 0..20000 {
    for i in 0..N { let x=a[i].wrapping_add(c[i]&0xFFFFF); c[i]=((x.wrapping_mul(3).wrapping_add(b[i]))^(x>>3)).wrapping_sub(b[i]); }
    s+=c[7] as u64+c[N-1] as u64; a[0]=c[1]; }
  for i in 0..N { s+=c[i] as u64; }
  println!("{}",s); }
