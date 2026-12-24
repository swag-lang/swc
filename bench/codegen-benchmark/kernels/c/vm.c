#include <stdio.h>
#include <stdint.h>
enum { SET, MOVE, ADD, MUL, AND, HALF, ADDI, LOAD, STORE, JUMP, LESS, ZERO, CALL, RETURN, STOP };
typedef struct { uint8_t op, a, b, c; int32_t imm; } Code;
/* Counts the primes under 5,000,000 with a sieve, then sums the steps of `x = x * 3 + 1` and `x = x / 2` by a call. */
static const Code code[] = {
  {SET, 0, 0, 0, 0}, {SET, 1, 0, 0, 5000000}, {SET, 2, 0, 0, 2}, {SET, 3, 0, 0, 1},
  {LOAD, 4, 2, 0, 0}, {ZERO, 4, 0, 0, 7}, {JUMP, 0, 0, 0, 12},
  {ADDI, 0, 0, 0, 1}, {ADD, 5, 2, 2, 0}, {LESS, 5, 1, 0, 11}, {JUMP, 0, 0, 0, 12}, {JUMP, 0, 0, 0, 15},
  {ADDI, 2, 2, 0, 1}, {LESS, 2, 1, 0, 4}, {JUMP, 0, 0, 0, 18},
  {STORE, 3, 5, 0, 0}, {ADD, 5, 5, 2, 0}, {JUMP, 0, 0, 0, 9},
  {SET, 6, 0, 0, 1}, {SET, 7, 0, 0, 300000}, {SET, 8, 0, 0, 0}, {SET, 12, 0, 0, 1},
  {MOVE, 9, 6, 0, 0}, {CALL, 0, 0, 0, 28}, {ADD, 8, 8, 10, 0}, {ADDI, 6, 6, 0, 1}, {LESS, 6, 7, 0, 22}, {STOP, 0, 0, 0, 0},
  {SET, 10, 0, 0, 0}, {SET, 13, 0, 0, 1}, {SET, 14, 0, 0, 3},
  {LESS, 13, 9, 0, 33}, {RETURN, 0, 0, 0, 0},
  {ADDI, 10, 10, 0, 1}, {AND, 11, 9, 12, 0}, {ZERO, 11, 0, 0, 39}, {MUL, 9, 9, 14, 0}, {ADDI, 9, 9, 0, 1}, {JUMP, 0, 0, 0, 31},
  {HALF, 9, 9, 0, 0}, {JUMP, 0, 0, 0, 31}};
static int64_t memory[5000001];
static int64_t r[16];
static uint64_t run(void) {
  long pc = 0, link = 0; uint64_t count = 0;
  for (;;) {
    const Code *i = &code[pc++]; count++;
    switch (i->op) {
    case SET: r[i->a] = i->imm; break;
    case MOVE: r[i->a] = r[i->b]; break;
    case ADD: r[i->a] = r[i->b] + r[i->c]; break;
    case MUL: r[i->a] = r[i->b] * r[i->c]; break;
    case AND: r[i->a] = r[i->b] & r[i->c]; break;
    case HALF: r[i->a] = r[i->b] >> 1; break;
    case ADDI: r[i->a] = r[i->b] + i->imm; break;
    case LOAD: r[i->a] = memory[r[i->b] + i->imm]; break;
    case STORE: memory[r[i->b] + i->imm] = r[i->a]; break;
    case JUMP: pc = i->imm; break;
    case LESS: if (r[i->a] < r[i->b]) pc = i->imm; break;
    case ZERO: if (r[i->a] == 0) pc = i->imm; break;
    case CALL: link = pc; pc = i->imm; break;
    case RETURN: pc = link; break;
    default: return count;
    }
  }
}
int main(void) { uint64_t count = run(); printf("%lld %lld %llu\n", (long long)r[0], (long long)r[8], (unsigned long long)count); return 0; }
