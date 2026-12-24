#global private

func toto() {}
func toto() => 0
func toto!{T}() => 0
func toto!{T}(a, b: s32) => 0
func toto!{T}(a, b: ...) => 0
func toto!{T, N: s32}(a, b: bool...) => 0
func toto!{T, N: s32}(a, b: bool...) => 0

#assert(func|mask = base | (bit)|()->s32 { return mask })

func withGroupedFieldDefaults(value: struct { x, y: s32 = 0 }) {}

func declarationWithoutBody()
func declarationWithoutBody(value: s32)->s32 fail

func toto!{T}(a: T) where T == s32 => 0
func toto!{T = s32, N: s32 = 4}(a: T) where N > 0 => 0
func toto!{T is Bound}(a: *T) => 0
func const toto!{T}() => 0
func impl toto!{T}() => 0
func toto!{
    T,
    N: s32
}() => 0
