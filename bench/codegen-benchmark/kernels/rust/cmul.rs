const N:usize=16384;
fn main(){ let mut re0=vec![0f32;N]; let mut im0=vec![0f32;N]; let mut re=vec![0f32;N]; let mut im=vec![0f32;N];
  for i in 0..N { re0[i]=(i%4) as f32; im0[i]=((i+1)%3) as f32; }
  let mut s=0f64;
  for _ in 0..3000 {
    for i in 0..N { re[i]+=re0[i]; im[i]+=im0[i]; }
    for _ in 0..8 { for i in 0..N { let a=re[i]; let b=im[i]; re[i]=a*0.5-b*0.25; im[i]=a*0.25+b*0.5; } }
    s+=re[7] as f64+im[N-1] as f64; }
  for i in 0..N { s+=re[i] as f64+im[i] as f64; }
  println!("{:.8}",s); }
