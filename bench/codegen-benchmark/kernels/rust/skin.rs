const N: usize = 40000;
const BONES: usize = 64;
type Matrix = [[f32; 4]; 3];
#[derive(Clone, Copy, Default)]
struct Vec3 { x: f32, y: f32, z: f32 }
#[derive(Clone, Copy, Default)]
struct Vertex { at: Vec3, normal: Vec3, weights: [f32; 4], bones: [u8; 4] }
fn next(seed: &mut u32) -> u32 { *seed = seed.wrapping_mul(1664525).wrapping_add(1013904223); *seed >> 8 }
fn unit(seed: &mut u32) -> f32 { (next(seed) & 0xFFFF) as f32 / 65536.0 }
fn main() {
  let mut vertices = vec![Vertex::default(); N]; let mut bones = [[[0f32; 4]; 3]; BONES];
  let mut places = vec![Vec3::default(); N]; let mut normals = vec![Vec3::default(); N]; let mut seed = 12345u32; let s = &mut seed;
  for v in vertices.iter_mut() {
    v.at.x = unit(s) * 2.0 - 1.0; v.at.y = unit(s) * 2.0 - 1.0; v.at.z = unit(s) * 2.0 - 1.0;
    v.normal.x = unit(s); v.normal.y = unit(s); v.normal.z = 1.0;
    let mut rest = 1f32;
    for k in 0..4 { v.bones[k] = (next(s) % BONES as u32) as u8; v.weights[k] = if k == 3 { rest } else { rest * unit(s) }; rest -= v.weights[k]; }
  }
  let mut sum = 0f64;
  for frame in 0..150 {
    for b in 0..BONES {
      let angle = ((frame * 7 + b * 13) % 100) as f32 * 0.01; let c = 1.0 - angle * angle * 0.5; let s = angle - angle * angle * angle / 6.0;
      bones[b] = [[c, -s, 0.0, angle], [s, c, 0.0, angle * 0.5], [0.0, 0.0, 1.0, -angle]];
    }
    for ((v, place), normal) in vertices.iter().zip(places.iter_mut()).zip(normals.iter_mut()) {
      let b: [&Matrix; 4] = [&bones[v.bones[0] as usize], &bones[v.bones[1] as usize], &bones[v.bones[2] as usize], &bones[v.bones[3] as usize]];
      let mut m = [[0f32; 4]; 3];
      for r in 0..3 { for c in 0..4 { m[r][c] = b[0][r][c] * v.weights[0] + b[1][r][c] * v.weights[1] + b[2][r][c] * v.weights[2] + b[3][r][c] * v.weights[3]; } }
      let (p, n) = (v.at, v.normal);
      place.x = m[0][0] * p.x + m[0][1] * p.y + m[0][2] * p.z + m[0][3];
      place.y = m[1][0] * p.x + m[1][1] * p.y + m[1][2] * p.z + m[1][3];
      place.z = m[2][0] * p.x + m[2][1] * p.y + m[2][2] * p.z + m[2][3];
      let x = m[0][0] * n.x + m[0][1] * n.y + m[0][2] * n.z;
      let y = m[1][0] * n.x + m[1][1] * n.y + m[1][2] * n.z;
      let z = m[2][0] * n.x + m[2][1] * n.y + m[2][2] * n.z;
      let scale = 1.0 / (x * x + y * y + z * z).sqrt();
      *normal = Vec3 { x: x * scale, y: y * scale, z: z * scale };
    }
    for i in (0..N).step_by(100) { sum += (places[i].x + normals[i].y) as f64; }
  }
  println!("{}", (sum * 0.1 + 0.5) as i64);
}
