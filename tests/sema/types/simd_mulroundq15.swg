#global private
using Swag

alias Q15x8  = #simd [8] s16
alias Q15x16 = #simd [16] s16

var narrow: Q15x8
var wide:   Q15x16
#assert(#typeof(Swag.vecMulRoundQ15(narrow, narrow)) == Q15x8)
#assert(#typeof(Swag.vecMulRoundQ15(wide, wide)) == Q15x16)
