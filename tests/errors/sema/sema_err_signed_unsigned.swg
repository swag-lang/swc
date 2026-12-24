#global private

// Casting a negative value to an unsigned type is rejected for every unsigned width.
#assert(-10_u32 == -10)      // swc-expected-error {{sema_err_signed_unsigned}}
#assert(-1_u8 == 255)        // swc-expected-error {{sema_err_signed_unsigned}}
#assert(-1_u16 == 65535)     // swc-expected-error {{sema_err_signed_unsigned}}
#assert(-5_u64 == 0)         // swc-expected-error {{sema_err_signed_unsigned}}

// Mixed signed and unsigned operands use a wider signed type when it can hold both ranges.
#assert(0_u8 + (-1_s8) == -1_s16)
#assert(0_u16 + (-1_s8) == -1_s32)
#assert(0_u32 + (-1_s16) == -1_s64)

// Comparisons use the same mathematical interpretation instead of wrapping the negative side.
#assert(-1_s8 < 0_u8)

// Positive values use the same lossless mixed-sign promotion.
#assert(0_u8 + 1_s8 == 1)
#assert(#typeof(0_u8 + 1_s8) == s16)
