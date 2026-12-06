#global private

var A: maybe *s32
#assert(#typeof(A) == maybe *s32)
#assert(#nameof(#typeof(A)) == "maybe *s32")
var B: maybe *maybe *s32

var AA: maybe [*] s32
#assert(#typeof(AA) == maybe [*] s32)
#assert(#nameof(#typeof(AA)) == "maybe [*] s32")
var BB: maybe [*] maybe [*] s32

var C: maybe *const s32
#assert(#typeof(C) == maybe *const s32)
#assert(#nameof(#typeof(C)) == "maybe *const s32")

var E: maybe [*] const s32
#assert(#typeof(E) == maybe [*] const s32)
#assert(#nameof(#typeof(E)) == "maybe [*] const s32")

var F: maybe [..] const s32
#assert(#typeof(F) == maybe [..] const s32)
#assert(#nameof(#typeof(F)) == "maybe [..] const s32")

enum H { A = 0 }
var I: maybe *H
