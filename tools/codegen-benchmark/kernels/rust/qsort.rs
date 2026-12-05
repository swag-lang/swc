const N:usize=10_000_000;
fn qs(a:&mut [u32],mut lo:isize,mut hi:isize){ while lo<hi { let p=a[((lo+hi)>>1) as usize]; let (mut i,mut j)=(lo,hi);
  while i<=j { while a[i as usize]<p {i+=1;} while a[j as usize]>p {j-=1;} if i<=j { a.swap(i as usize,j as usize); i+=1; j-=1; } }
  if j-lo<hi-i { qs(a,lo,j); lo=i; } else { qs(a,i,hi); hi=j; } } }
fn main(){ let mut a=vec![0u32;N]; let mut s:u32=12345; for i in 0..N { s=s.wrapping_mul(1664525).wrapping_add(1013904223); a[i]=s; }
  qs(&mut a,0,(N-1) as isize); let mut c:u64=0; let mut ok=1; for i in 0..N { c=c.wrapping_add(a[i] as u64*(i as u64+1)); if i>0 && a[i-1]>a[i] {ok=0;} } println!("{} {}",c,ok); }
