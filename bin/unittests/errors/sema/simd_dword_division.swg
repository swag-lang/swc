#global private

alias U32x8 = #simd [8] u32
alias S32x4 = #simd [4] s32

func divZero(value: U32x8)->U32x8          => value / 0_u32    // swc-expected-error {{safety_err_division_zero}}
func remZero(value: S32x4)->S32x4          => value % 0_s32    // swc-expected-error {{safety_err_division_zero}}
func remVector(a, b: U32x8)->U32x8         => a % b            // swc-expected-error {{sema_err_simd_operator}}
func remTooWide(value: S32x4)->S32x4       => value % 2_147_483_648     // swc-expected-error {{sema_err_literal_overflow}}

const U32LaneZero = cast(U32x8, [1, 3, 0x0100_0000, 7, 31, 0, 256, 65_537])
const S32LaneZero = cast(S32x4, [-1, 0, -2_147_483_648, -7])
const S32Divisors = cast(S32x4, [-1, 3, -2_147_483_648, -7])

func divLaneZero(value: U32x8)->U32x8         => value / U32LaneZero    // swc-expected-error {{safety_err_division_zero}}
func remLaneZero(value: S32x4)->S32x4         => value % S32LaneZero    // swc-expected-error {{safety_err_division_zero}}
func divMismatch(value: U32x8)->U32x8         => value / S32Divisors    // swc-expected-error {{sema_err_binary_operand_type}}

func assignLaneZero(value: U32x8)->U32x8
{
    var result = value
    result %= U32LaneZero     // swc-expected-error {{safety_err_division_zero}}
    return result
}
