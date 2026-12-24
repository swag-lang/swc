#[derive(Clone, Copy)] enum Op { Set, Move, Add, Mul, And, Half, AddImm, Load, Store, Jump, IfLess, IfZero, Call, Return, Stop }
use Op::*;
struct Code { op: Op, a: u8, b: u8, c: u8, imm: i32 }
const fn code(op: Op, a: u8, b: u8, c: u8, imm: i32) -> Code { Code { op, a, b, c, imm } }
// Counts the primes under 5,000,000 with a sieve, then sums the steps of `x = x * 3 + 1` and `x = x / 2` by a call.
static PROGRAM: [Code; 41] = [
  code(Set, 0, 0, 0, 0), code(Set, 1, 0, 0, 5000000), code(Set, 2, 0, 0, 2), code(Set, 3, 0, 0, 1),
  code(Load, 4, 2, 0, 0), code(IfZero, 4, 0, 0, 7), code(Jump, 0, 0, 0, 12), code(AddImm, 0, 0, 0, 1),
  code(Add, 5, 2, 2, 0), code(IfLess, 5, 1, 0, 11), code(Jump, 0, 0, 0, 12), code(Jump, 0, 0, 0, 15),
  code(AddImm, 2, 2, 0, 1), code(IfLess, 2, 1, 0, 4), code(Jump, 0, 0, 0, 18), code(Store, 3, 5, 0, 0),
  code(Add, 5, 5, 2, 0), code(Jump, 0, 0, 0, 9), code(Set, 6, 0, 0, 1), code(Set, 7, 0, 0, 300000),
  code(Set, 8, 0, 0, 0), code(Set, 12, 0, 0, 1), code(Move, 9, 6, 0, 0), code(Call, 0, 0, 0, 28),
  code(Add, 8, 8, 10, 0), code(AddImm, 6, 6, 0, 1), code(IfLess, 6, 7, 0, 22), code(Stop, 0, 0, 0, 0),
  code(Set, 10, 0, 0, 0), code(Set, 13, 0, 0, 1), code(Set, 14, 0, 0, 3), code(IfLess, 13, 9, 0, 33),
  code(Return, 0, 0, 0, 0), code(AddImm, 10, 10, 0, 1), code(And, 11, 9, 12, 0), code(IfZero, 11, 0, 0, 39),
  code(Mul, 9, 9, 14, 0), code(AddImm, 9, 9, 0, 1), code(Jump, 0, 0, 0, 31), code(Half, 9, 9, 0, 0),
  code(Jump, 0, 0, 0, 31)];
fn run(r: &mut [i64; 16], memory: &mut [i64]) -> u64 {
  let (mut pc, mut link, mut count) = (0usize, 0usize, 0u64);
  loop {
    let i = &PROGRAM[pc]; pc += 1; count += 1; let (a, b, c, imm) = (i.a as usize, i.b as usize, i.c as usize, i.imm as i64);
    match i.op {
      Set => r[a] = imm,
      Move => r[a] = r[b],
      Add => r[a] = r[b].wrapping_add(r[c]),
      Mul => r[a] = r[b].wrapping_mul(r[c]),
      And => r[a] = r[b] & r[c],
      Half => r[a] = r[b] >> 1,
      AddImm => r[a] = r[b].wrapping_add(imm),
      Load => r[a] = memory[r[b].wrapping_add(imm) as usize],
      Store => memory[r[b].wrapping_add(imm) as usize] = r[a],
      Jump => pc = imm as usize,
      IfLess => if r[a] < r[b] { pc = imm as usize },
      IfZero => if r[a] == 0 { pc = imm as usize },
      Call => { link = pc; pc = imm as usize }
      Return => pc = link,
      Stop => return count,
    }
  }
}
fn main() { let mut r = [0i64; 16]; let mut memory = vec![0i64; 5000001]; let count = run(&mut r, &mut memory); println!("{} {} {}", r[0], r[8], count); }
