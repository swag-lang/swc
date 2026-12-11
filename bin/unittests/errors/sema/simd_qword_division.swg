#global private

alias U64x2 = #simd [2] u64
alias U64x4 = #simd [4] u64
alias S64x4 = #simd [4] s64

const UnsignedNonPower = cast(U64x2, [2, 7])
const SignedNonPower   = cast(S64x4, [-1, -7, Swag.S64.Min, 8])
const DivisorsWide     = cast(U64x4, [1, 2, 4, 8])
const DivisorsSigned   = cast(#simd [2] s64, [1, 2])
const LaneZero         = cast(S64x4, [-1, -7, Swag.S64.Min, 0])

func zero(value: U64x2)->U64x2                 => value / 0_u64                // swc-expected-error {{safety_err_division_zero}}
func nonPower(value: U64x2)->U64x2             => value / 7_u64                // swc-expected-error {{sema_err_simd_operator}}
func negativeNonPower(value: S64x4)->S64x4     => value % -7_s64               // swc-expected-error {{sema_err_simd_operator}}
func dynamic(value: S64x4, divisor: s64)->S64x4 => value / divisor              // swc-expected-error {{sema_err_simd_operator}}
func scalarDividend(value: U64x2)->U64x2       => 8_u64 / value                // swc-expected-error {{sema_err_simd_operator}}
func overflow(value: S64x4)->S64x4             => value / 0x8000_0000_0000_0000 // swc-expected-error {{sema_err_literal_overflow}}

func vectorNonPower(value: U64x2)->U64x2         => value % UnsignedNonPower // swc-expected-error {{sema_err_simd_operator}}
func vectorNegativeNonPower(value: S64x4)->S64x4 => value / SignedNonPower   // swc-expected-error {{sema_err_simd_operator}}
func vectorZero(value: S64x4)->S64x4             => value / LaneZero         // swc-expected-error {{safety_err_division_zero}}
func vectorDynamic(value, divisor: U64x2)->U64x2 => value % divisor          // swc-expected-error {{sema_err_simd_operator}}
func vectorWrongWidth(value: U64x2)->U64x2       => value / DivisorsWide     // swc-expected-error {{sema_err_binary_operand_type}}
func vectorWrongSignedness(value: U64x2)->U64x2  => value / DivisorsSigned   // swc-expected-error {{sema_err_binary_operand_type}}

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

func assignLaneZero(value: S64x4)->S64x4
{
    var result = value
    result %= LaneZero  // swc-expected-error {{safety_err_division_zero}}
    return result
}
