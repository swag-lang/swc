#global private

const A: maybe *s32 = null
#assert(A == null)
const B: maybe string = null
#assert(B == null)

const C: maybe [..] maybe string = null
#assert(C == null)
const D: maybe any = null
#assert(D == null)

const E = "toto"
#assert(E != null)
#assert(E == "toto")
