fn main(){ let (w,h,max)=(2400i32,2400i32,200i32); let mut inside=0u64;
  for py in 0..h { for px in 0..w {
    let cr=-2.0+3.0*(px as f64)/(w as f64); let ci=-1.5+3.0*(py as f64)/(h as f64); let (mut zr,mut zi)=(0.0f64,0.0f64); let mut k=0;
    while k<max && zr*zr+zi*zi<=4.0 { let t=zr*zr-zi*zi+cr; zi=2.0*zr*zi+ci; zr=t; k+=1; }
    if k==max { inside+=1; } } }
  println!("{}",inside); }
