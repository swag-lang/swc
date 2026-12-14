const N:usize=3000;
fn a(i:usize,j:usize)->f64{ 1.0/(((i+j)*(i+j+1)/2+i+1) as f64) }
fn mul_av(x:&[f64],y:&mut [f64]){ for i in 0..N { let mut s=0.0; for j in 0..N { s+=a(i,j)*x[j]; } y[i]=s; } }
fn mul_atv(x:&[f64],y:&mut [f64]){ for i in 0..N { let mut s=0.0; for j in 0..N { s+=a(j,i)*x[j]; } y[i]=s; } }
fn main(){ let mut u=vec![1.0f64;N]; let mut v=vec![0.0f64;N]; let mut t=vec![0.0f64;N];
  for _ in 0..10 { mul_av(&u,&mut t); mul_atv(&t,&mut v); mul_av(&v,&mut t); mul_atv(&t,&mut u); }
  let (mut vbv,mut vv)=(0.0,0.0); for i in 0..N { vbv+=u[i]*v[i]; vv+=v[i]*v[i]; } println!("{:.9}",(vbv/vv).sqrt()); }
