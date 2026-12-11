#global private

alias U16x8  = #simd [8] u16
alias U16x16 = #simd [16] u16
alias S16x8  = #simd [8] s16

func divZero(value: U16x8)->U16x8         => value / 0_u16     // swc-expected-error {{safety_err_division_zero}}
func remZero(value: U16x16)->U16x16       => value % 0_u16     // swc-expected-error {{safety_err_division_zero}}
func remVector(a, b: U16x16)->U16x16      => a % b             // swc-expected-error {{sema_err_simd_operator}}
func remSignedTooWide(a: S16x8)->S16x8    => a % 32_768        // swc-expected-error {{sema_err_literal_overflow}}

func divNegative(value: U16x8)->U16x8  => value / -7         // swc-expected-error {{sema_err_signed_unsigned}}
func remTooWide(value: U16x16)->U16x16 => value % 65_536     // swc-expected-error {{sema_err_literal_overflow}}

func assignZero(value: U16x16)->U16x16
{
    var result = value
    result /= 0_u16     // swc-expected-error {{safety_err_division_zero}}
    return result
}

func assignTooWide(value: U16x16)->U16x16
{
    var result = value
    var scalar = 511_u32
    result, scalar %= 65_536_u32     // swc-expected-error {{sema_err_literal_overflow}}
    return result
}

const U16LaneZero = cast(U16x8, [1, 0, 3, 7, 11, 13, 17, 19])
const S16LaneZero = cast(S16x8, [-1, 2, -3, 7, -11, 13, -17, 0])

func divLaneZero(value: U16x8)->U16x8 => value / U16LaneZero     // swc-expected-error {{safety_err_division_zero}}
func remLaneZero(value: S16x8)->S16x8 => value % S16LaneZero     // swc-expected-error {{safety_err_division_zero}}

func assignLaneZero(value: U16x8)->U16x8
{
    var result = value
    result /= U16LaneZero     // swc-expected-error {{safety_err_division_zero}}
    return result
}
