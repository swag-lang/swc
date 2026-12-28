#global private

func Sum3(a: s32, b: s32, c: s32)->s32
{
    return a + b + c
}

func Sum3Default(a: s32, b: s32 = 5, c: s32 = 6)->s32
{
    return a + b + c
}

#test
{
    var R = Sum3(a: 1, c: 3, b: 2)
    Swag.require(R == 6)
}

#test
{
    var R = Sum3(1, c: 3, b: 2)
    Swag.require(R == 6)
}

#test
{
    var R = Sum3Default(c: 3, a: 1)
    Swag.require(R == 9)
}

// A parameter marked 'Swag.Named' binds only a named argument, and can still be left to its default.
func namedOnlyMove(src: s32, #[Swag.Named] dst: s32)->s32    => src * 10 + dst
func namedOnlyDefault(a: s32, #[Swag.Named] b: s32 = 5)->s32 => a + b
func namedOnlyOverload(a: s32, #[Swag.Named] b: s32)->s32    => a + b
func namedOnlyOverload(a: s32, b: string)->s32 { discard b
    return a }
func namedOnlyGeneric!{T}(a: T, #[Swag.Named] b: T)->T => a + b

#test
{
    Swag.require(namedOnlyMove(1, dst: 2) == 12)
    Swag.require(namedOnlyMove(dst: 2, src: 1) == 12)
    Swag.require(namedOnlyDefault(1) == 6)
    Swag.require(namedOnlyDefault(1, b: 1) == 2)
    Swag.require(namedOnlyOverload(1, b: 2) == 3)
    Swag.require(namedOnlyOverload(1, "x") == 1)
    Swag.require(namedOnlyGeneric(1, b: 2) == 3)
}
