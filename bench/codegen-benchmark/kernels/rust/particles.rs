#[derive(Clone,Copy)] struct V{x:f32,y:f32,z:f32}
fn add(a:V,b:V)->V{ V{x:a.x+b.x,y:a.y+b.y,z:a.z+b.z} }
fn mul(a:V,s:f32)->V{ V{x:a.x*s,y:a.y*s,z:a.z*s} }
const N:usize=1000;
fn main(){ let mut pos=vec![V{x:0.0,y:0.0,z:0.0};N]; let mut vel=pos.clone();
  for i in 0..N { pos[i]=V{x:(i%10) as f32,y:(i%7) as f32,z:(i%3) as f32}; }
  for _ in 0..20000 { for i in 0..N { let acc=mul(pos[i],-0.01); vel[i]=add(vel[i],mul(acc,0.01)); pos[i]=add(pos[i],mul(vel[i],0.01)); } }
  let mut t=0.0f64; for i in 0..N { t+=(pos[i].x+pos[i].y+pos[i].z) as f64; } println!("{:.0}", 10.0 * t); }
