const N:usize=1024;
fn axpy(out:&mut [f32],row:&[f32],s:f32){ for j in 0..out.len() { out[j]+=s*row[j]; } }
fn main(){ let mut a=vec![0f32;N*N]; let mut b=vec![0f32;N*N]; let mut c=vec![0f32;N*N];
  for i in 0..N*N { a[i]=(i%7) as f32*0.5; b[i]=(i%5) as f32*0.25; }
  for i in 0..N { for k in 0..N { let s=a[i*N+k]; axpy(&mut c[i*N..i*N+N],&b[k*N..k*N+N],s); } }
  let t:f64=c.iter().map(|&v| v as f64).sum(); println!("{:.1}",t); }
