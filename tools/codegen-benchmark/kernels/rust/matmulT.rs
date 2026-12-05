const N:usize=1024;
fn main(){ let mut a=vec![0f32;N*N]; let mut bt=vec![0f32;N*N]; let mut c=vec![0f32;N*N];
  for i in 0..N*N { a[i]=(i%7) as f32*0.5; bt[i]=(i%5) as f32*0.25; }
  for i in 0..N { for j in 0..N { let mut s=0f32; for k in 0..N { s+=a[i*N+k]*bt[j*N+k]; } c[i*N+j]=s; } }
  let t:f64=c.iter().map(|&v| v as f64).sum(); println!("{:.1}",t); }
