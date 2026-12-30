#[derive(Clone,Copy)] struct B{x:f64,y:f64,z:f64,vx:f64,vy:f64,vz:f64,m:f64}
fn adv(b:&mut [B;5],dt:f64){
  for i in 0..5 { for j in (i+1)..5 {
    let dx=b[i].x-b[j].x; let dy=b[i].y-b[j].y; let dz=b[i].z-b[j].z;
    let d2=dx*dx+dy*dy+dz*dz; let mag=dt/(d2*d2.sqrt());
    let mj=b[j].m; let mi=b[i].m;
    b[i].vx-=dx*mj*mag; b[i].vy-=dy*mj*mag; b[i].vz-=dz*mj*mag;
    b[j].vx+=dx*mi*mag; b[j].vy+=dy*mi*mag; b[j].vz+=dz*mi*mag; } }
  for i in 0..5 { b[i].x+=dt*b[i].vx; b[i].y+=dt*b[i].vy; b[i].z+=dt*b[i].vz; }
}
fn main(){
  let mut b=[B{x:0.0,y:0.0,z:0.0,vx:0.0,vy:0.0,vz:0.0,m:0.0};5];
  for i in 0..5 { let f=i as f64; b[i]=B{x:f*1.1+0.3,y:f*0.7-1.0,z:f*0.4+0.2,vx:0.01*f,vy:0.02*f,vz:-0.01*f,m:1.0+0.1*f}; }
  for _ in 0..10_000_000u64 { adv(&mut b,0.001); }
  let mut e=0.0; for i in 0..5 { e+=0.5*b[i].m*(b[i].vx*b[i].vx+b[i].vy*b[i].vy+b[i].vz*b[i].vz)+b[i].x+b[i].y+b[i].z; }
  println!("{:.0}", 100.0 * e); }
