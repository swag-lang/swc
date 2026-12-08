#pragma once
#include "Backend/Micro/MicroPass.h"

SWC_BEGIN_NAMESPACE();

// Turns the last self-call of a function that returns `x op self(...)` into a
// loop carrying an accumulator.
//
// A naive recursive `fib` returns `fib(n - 1) + fib(n - 2)`: two calls per
// level, the second one only to add its result. With an associative and
// commutative integer operation that wraps, `x op f(p)` equals `f(p)` computed
// with `x` folded into an accumulator, so the second call becomes a jump back
// to the start of the body with the new arguments, and every return combines
// its value with the accumulator:
//
//     acc = 0
//   top:
//     if n < 2 { return acc + n }
//     acc += fib(n - 1)
//     n    = n - 2 ; jump top
//
// This is the accumulator recursion elimination of LLVM's tail-call pass; it
// halves the calls of `fib`.
//
// The pass runs once on the converged pre-RA IR, where the recursive return is
// `call self ; c = ret ; s op= c ; ret = s ; add sp, K ; ret`. The function
// must touch the stack pointer only to reserve and release its frame, read
// physical registers only for its parameters at entry and for call results,
// and return its integer result in the return register on every path. The
// self-call's argument setup then already holds the parameters the jump back
// reads. Checked arithmetic (a jump to a panic between the call and the return)
// never matches.
class MicroAccumulateRecursionPass final : public MicroPass
{
public:
    std::string_view name() const override { return "accumulate-recursion"; }
    Result           run(MicroPassContext& context) override;
};

SWC_END_NAMESPACE();
