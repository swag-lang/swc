fn multiply(limbs: &mut [u32], count: &mut usize, by: u32) {
  let mut carry = 0u64;
  for l in &mut limbs[..*count] { carry += *l as u64 * by as u64; *l = carry as u32; carry >>= 32; }
  if carry != 0 { limbs[*count] = carry as u32; *count += 1; }
}
fn divide(limbs: &mut [u32], count: &mut usize, by: u32) -> u32 {
  let mut rest = 0u64;
  for l in limbs[..*count].iter_mut().rev() { rest = rest << 32 | *l as u64; *l = (rest / by as u64) as u32; rest %= by as u64; }
  while *count > 0 && limbs[*count - 1] == 0 { *count -= 1; }
  rest as u32
}
fn main() {
  let mut limbs = vec![0u32; 16384]; let mut count = 1; limbs[0] = 1;
  for i in 2..=20000 { multiply(&mut limbs, &mut count, i); }
  let (mut digits, mut sum) = (0i64, 0i64);
  while count > 0 { let mut part = divide(&mut limbs, &mut count, 1000000000); let mut k = 0; while k < 9 && (count > 0 || part != 0) { sum += (part % 10) as i64; part /= 10; digits += 1; k += 1; } }
  println!("{} {}", digits, sum);
}
