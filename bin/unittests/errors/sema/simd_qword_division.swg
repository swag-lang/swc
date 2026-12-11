#global private

alias U64x2 = #simd [2] u64
alias S64x4 = #simd [4] s64

const Divisors = cast(U64x2, [2, 8])

func zero(value: U64x2)->U64x2                 => value / 0_u64                // swc-expected-error {{safety_err_division_zero}}
func nonPower(value: U64x2)->U64x2             => value / 7_u64                // swc-expected-error {{sema_err_simd_operator}}
func negativeNonPower(value: S64x4)->S64x4     => value % -7_s64               // swc-expected-error {{sema_err_simd_operator}}
func dynamic(value: S64x4, divisor: s64)->S64x4 => value / divisor              // swc-expected-error {{sema_err_simd_operator}}
func vectorDivisor(value: U64x2)->U64x2        => value % Divisors             // swc-expected-error {{sema_err_simd_operator}}
func scalarDividend(value: U64x2)->U64x2       => 8_u64 / value                // swc-expected-error {{sema_err_simd_operator}}
func overflow(value: S64x4)->S64x4             => value / 0x8000_0000_0000_0000 // swc-expected-error {{sema_err_literal_overflow}}

func assignDynamic(value: U64x2, divisor: u64)->U64x2
{
    var result = value
    result %= divisor  // swc-expected-error {{sema_err_simd_operator}}
    return result
}

func assignZero(value: S64x4)->S64x4
{
    var result = value
    result /= 0  // swc-expected-error {{safety_err_division_zero}}
    return result
}
