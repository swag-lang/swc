const N:usize=1_000_000;
fn main(){ let mut x=vec![0f32;N]; let mut y=vec![0f32;N]; for i in 0..N { x[i]=(i%4) as f32; }
  for _ in 0..2000 { for i in 0..N { y[i]=y[i]+0.5*x[i]; } }
  let s:f64=y.iter().map(|&v| v as f64).sum(); println!("{:.1}",s); }
