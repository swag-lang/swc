#global private

#assert(s32 == s32)
#assert(s32 != u32)
#assert(not (s8 == s32))

#assert(cast(*const Swag.TypeInfo, #typeof(f32)).name == "f32")
#assert(cast(typeinfo, #typeof(f32)).name == "f32")

#assert(assume cast(*const Swag.TypeInfoPointer, #typeof(*f32)).pointedType.name == "f32")

struct A { R, G, B: s32 }
#assert((assume cast(*const Swag.TypeInfoStruct, #typeof(A)).fields).count == 3)

func semaTest001()
{
    using Swag

    let nativeInfo = bool
    #assert(#typeof(nativeInfo) == #typeof(*const TypeInfoNative))

    let arrayInfo = #type [2] s32
    #assert(#typeof(arrayInfo) == #typeof(*const TypeInfoArray))

    let literalArrayInfo = #typeof([1, 2, 3])
    #assert(#typeof(literalArrayInfo) == #typeof(*const TypeInfoArray))
    #assert(literalArrayInfo.kind == TypeInfoKind.Array)
    #assert(#typeof((1, 2, 3)).kind == TypeInfoKind.Struct)
}

const PA = assume cast(*const Swag.TypeInfoStruct, #typeof(A))
#assert(PA.fields[0].name() == "R")
#assert(PA.fields[1].name() == "G")
#assert(PA.fields[2].name() == "B")
#assert(PA.fields[2].pointedType() == s32)
#assert(PA.fields[0].offset == 0)
#assert(PA.fields[1].offset == 4)
#assert(PA.fields[2].offset == 8)

func semaTest002()
{
    var a: typeinfo = #typeof(f32)
    let b = a.flags | .Nullable
    discard b
}

func semaTest003()
{
    var a: typeinfo = #typeof(*f32)
    var b = assume cast(*const Swag.TypeInfoPointer, (a))
    var c = b.pointedType == f32
    discard c
}

func semaTest004()
{
    const a = #typeof(s32)
    const b = #typeof(s32)
    #assert(a == b)
    #assert(a == s32)
    #assert(s32 == a)

    const c: typeinfo = #typeof(s32)
    #assert(c == s32)

    const e: typeinfo = #typeof(f32)
    #assert(a != e)
    #assert(e != s32)
}

func semaTest005()
{
    const p = #typeof(*s32)
    #assert(assume cast(*const Swag.TypeInfoPointer, p).pointedType == s32)
}

#[Swag.ConstExpr]
func switchFieldTypeHit()->bool
{
    switch PA.fields[2].pointedType()
    {
    case s32:
        return true
    default:
        return false
    }
}

#assert(switchFieldTypeHit())

func semaTest006()
{
    const t = #typeof(A)
    #assert(cast(*const Swag.TypeInfo, t).name == "A")
}
