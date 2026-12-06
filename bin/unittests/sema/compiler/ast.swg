#global private

const LocalAstValue = #run
{
    var value = 2
    #ast "value += 5"
    #ast
    {
        return "value += 7"
    }
    return value
}

#assert(LocalAstValue == 14)

const LocalAstParts = #run
{
    var value = 1
    const Increment = 41
    #ast("value += ", Increment)
    return value
}

#assert(LocalAstParts == 42)

struct GeneratedFields
{
    #ast
    {
        return "x, y: s32 = 42"
    }
}

struct GenericFields!{T}
{
    #ast
    {
        return #stringof("first, second: ", #typeof(T).name)
    }

    label: string
}

struct GenericPartsFields!{T}
{
    #ast("first, second: ", #typeof(T).name)

    label: string
}

enum GeneratedEnum
{
    #ast
    {
        return "One = 1,\nTwo = 2"
    }
}

#[Swag.Compiler]
func appendAst(buf: [*] u8, start: s32, val: string)->s32
{
    Swag.memcpy(buf + start, val.buffer, cast(u64, val.count))
    return start + cast(s32, val.count)
}

struct Vector3
{
    #ast
    {
        var buf: [256] u8
        var len = 0
        len = appendAst(buf, len, "x: f32 = 1\n")
        len = appendAst(buf, len, "y: f32 = 2\n")
        len = appendAst(buf, len, "z: f32 = 3\n")
        return cast(string, Swag.makeSlice(ref buf[0], cast(u64, len)))
    }
}

struct AstStringBox
{
    text: string
}

impl AstStringBox
{
    #[Swag.ConstExpr, Swag.Implicit]
    mtd const opCast()->string => .text
}

#ast AstStringBox{"const GeneratedFromStringBox = 456"}
#assert(GeneratedFromStringBox == 456)

#ast "const GlobalGenerated = 123"
#assert(GlobalGenerated == 123)

#ast "const ForwardGeneratedA = ForwardGeneratedB + 2\nconst ForwardGeneratedB = 5"
#assert(ForwardGeneratedA == 7)

#ast
{
    return """\
        const GeneratedGraphA = GeneratedGraphB | GeneratedGraphC\n\
        const GeneratedGraphB = GeneratedGraphD & GeneratedGraphE\n\
        const GeneratedGraphC = GeneratedGraphF >> 1\n\
        const GeneratedGraphD = 1\n\
        const GeneratedGraphE = 3\n\
        const GeneratedGraphF = 8"""
}
#assert(GeneratedGraphA == 5)

#run
{
    let fields: GeneratedFields
    #assert(fields.x == 42)
    #assert(fields.y == 42)

    var genericBool: GenericFields!{bool}
    #assert(#typeof(genericBool.first) == bool)
    #assert(#typeof(genericBool.second) == bool)
    #assert(#typeof(genericBool.label) == string)

    var genericFloat: GenericFields!{f64}
    #assert(#typeof(genericFloat.first) == f64)
    #assert(#typeof(genericFloat.second) == f64)

    var genericParts: GenericPartsFields!{u16}
    #assert(#typeof(genericParts.first) == u16)
    #assert(#typeof(genericParts.second) == u16)
    #assert(#typeof(genericParts.label) == string)

    let vec: Vector3
    #assert(vec.x == 1)
    #assert(vec.y == 2)
    #assert(vec.z == 3)

    #assert(cast(s32, GeneratedEnum.One) == 1)
    #assert(cast(s32, GeneratedEnum.Two) == 2)
}
