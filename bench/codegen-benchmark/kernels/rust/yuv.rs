const W: usize = 1280;
const H: usize = 720;
fn clamp(x: i32) -> u8 { if x < 0 { 0 } else if x > 255 { 255 } else { x as u8 } }
fn split(image: &[u8], luma: &mut [u8], blue: &mut [u8], red: &mut [u8]) {
  for y in 0..H { for x in 0..W {
    let p = &image[(y * W + x) * 4..][..4];
    luma[y * W + x] = ((66 * p[0] as i32 + 129 * p[1] as i32 + 25 * p[2] as i32 + 128) / 256 + 16) as u8;
  } }
  for y in 0..H / 2 { for x in 0..W / 2 {
    let p = &image[(y * W + x) * 8..][..8]; let q = &image[(y * W + x) * 8 + W * 4..][..8];
    let of = |i: usize| p[i] as i32 + p[i + 4] as i32 + q[i] as i32 + q[i + 4] as i32;
    let r = of(0); let g = of(1); let b = of(2);
    blue[y * W / 2 + x] = (((-38 * r - 74 * g + 112 * b + 512) >> 10) + 128) as u8;
    red[y * W / 2 + x] = (((112 * r - 94 * g - 18 * b + 512) >> 10) + 128) as u8;
  } }
}
fn join(back: &mut [u8], luma: &[u8], blue: &[u8], red: &[u8]) {
  for y in 0..H { for x in 0..W {
    let half = y / 2 * (W / 2) + x / 2;
    let c = 298 * (luma[y * W + x] as i32 - 16) + 128; let d = blue[half] as i32 - 128; let e = red[half] as i32 - 128;
    let p = &mut back[(y * W + x) * 4..][..4];
    p[0] = clamp((c + 409 * e) >> 8); p[1] = clamp((c - 100 * d - 208 * e) >> 8); p[2] = clamp((c + 516 * d) >> 8); p[3] = 255;
  } }
}
fn main() {
  let mut image = vec![255u8; W * H * 4]; let mut back = vec![0u8; W * H * 4];
  let mut luma = vec![0u8; W * H]; let mut blue = vec![0u8; W * H / 4]; let mut red = vec![0u8; W * H / 4];
  for i in 0..W * H { image[i * 4] = (i * 3) as u8; image[i * 4 + 1] = (i / W + i) as u8; image[i * 4 + 2] = (i * i >> 8) as u8; }
  let mut sum = 0u64;
  for round in 0..60 {
    split(&image, &mut luma, &mut blue, &mut red); join(&mut back, &luma, &blue, &red);
    let mut i = round;
    while i < W * H * 4 { sum = sum.wrapping_mul(31).wrapping_add(back[i] as u64); i += 997; }
    image[round * 5000] ^= 255;
  }
  println!("{}", sum);
}
