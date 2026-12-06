#global private

const A: maybe *s32 = null
#assert(A == null)
const B: maybe string = null
#assert(B == null)

#assert(A == B)     // swc-expected-error {{sema_err_compare_operand_type}}

const C: maybe [..] string = null
#assert(C == null)
const D: maybe any = null
#assert(D == null)

const E = "toto"
#assert(E != null)
#assert(E == "toto")
