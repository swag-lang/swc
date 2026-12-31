const N:usize=16384;
fn main(){ let mut a=vec![0u8;N]; let mut b=vec![0u8;N]; let mut c=vec![0u8;N];
  for i in 0..N { a[i]=((i as u64)*2654435761%251) as u8; b[i]=((i as u64)*40503%241) as u8; }
  let mut s:u64=0;
  for r in 0..40000usize {
    let k=r as u8;
    for i in 0..N { c[i]=((c[i].wrapping_add(a[i])^k).wrapping_add(b[i])).wrapping_sub(0x21); }
    s+=c[7] as u64+c[N-1] as u64; a[0]=c[1]; }
  for i in 0..N { s+=c[i] as u64; }
  println!("{}",s); }
