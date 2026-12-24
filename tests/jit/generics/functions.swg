#global private

func echo!{T}(value: T)->T                            => value
func doubleLeftLiteral!{T}(value: T)                  => 2 * value
func mixedMultiply!{T = s32, V = s32}(a: T, b: V)     => a * b
func defaultValue!{T = s32}()->T                      => 11
func bias!{N: s32 = 3}(value: s32)->s32               => value + N
func arrayCount!{T, N: s32}(values: [N] T)->s32       => N
func partialCount!{T, N: s32 = 2}(values: [N] T)->s32 => N

#assert(#typeof(defaultValue()) == s32)
#assert(#typeof(defaultValue!{f64}()) == f64)

#test
{
    let values: [4] u16 = [10_u16, 20, 30, 40]
    let pair:   [2] s32 = [1, 2]

    Swag.require(echo!{s32}(7) == 7)
    Swag.require(echo(true) == true)
    Swag.require(doubleLeftLiteral!{s32}(21) == 42)
    Swag.require(doubleLeftLiteral(2.5_f32) == 5.0_f32)
    Swag.require(mixedMultiply(1_s32, 2_f32) == 2.0_f32)
    Swag.require(defaultValue() == 11)
    Swag.require(defaultValue!{f64}() == 11.0)
    Swag.require(bias(7) == 10)
    Swag.require(bias!{10}(7) == 17)
    Swag.require(arrayCount!{u16, 4}(values) == 4)
    Swag.require(arrayCount(values) == 4)
    Swag.require(partialCount!{s32}(pair) == 2)
}

#test
{
    func localDouble!{T}(value: T) => 2 * value
    func localMixedMultiply!{T = s32, V = s32}(a: T, b: V) => a * b

    Swag.require(localDouble!{s32}(21) == 42)
    Swag.require(localDouble(2.5_f32) == 5.0_f32)
    Swag.require(localMixedMultiply(1_s32, 2_f32) == 2.0_f32)
}
