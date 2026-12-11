#global private

alias U32x8 = #simd [8] u32
alias S32x4 = #simd [4] s32

func divZero(value: U32x8)->U32x8          => value / 0_u32    // swc-expected-error {{safety_err_division_zero}}
func remZero(value: S32x4)->S32x4          => value % 0_s32    // swc-expected-error {{safety_err_division_zero}}
func divVariable(a: U32x8, b: u32)->U32x8 => a / b            // swc-expected-error {{sema_err_simd_operator}}
func remVector(a, b: U32x8)->U32x8         => a % b            // swc-expected-error {{sema_err_simd_operator}}
func remTooWide(value: S32x4)->S32x4       => value % 2_147_483_648     // swc-expected-error {{sema_err_literal_overflow}}
