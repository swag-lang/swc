#global private

func semaTest001()
{
    var a: any = 12
    var b: s32 = assume cast(s32, a)
    Swag.assert(b == 12)
}

func semaTest002()
{
    func takes(_: s32) {}
    var a: any = 12
    takes(assume cast(s32, a))
}

func semaTest003()
{
    var a: any = true
    if assume cast(bool, a) {}
}

func semaTest004()
{
    var a: any   = 42
    let refValue = assume cast(*const s32, a)
    let ptrValue = assume cast(*const s32, a)
    Swag.assert(deref refValue == 42)
    Swag.assert(deref ptrValue == 42)
}

struct AnyCastBase
{
    value: s32 = 0
}

struct AnyCastDerived
{
    using base: AnyCastBase
    extra:      s32 = 0
}

struct AnyCompareType {}

func semaTest005()
{
    var boxed: any = AnyCastDerived{base: AnyCastBase{value: 9}, extra: 2}
    let baseRef    = assume cast(*const AnyCastBase, boxed)
    let basePtr    = assume cast(*const AnyCastBase, boxed)
    Swag.assert(baseRef.value == 9)
    Swag.assert(basePtr.value == 9)
}

func semaTest006()
{
    var x: any = 6
    Swag.assert(x is s32)
    Swag.assert(not (x is bool))

    x = AnyCompareType{}
    Swag.assert(x is AnyCompareType)
}

func acceptNullableStringFromAny(value: maybe string)
{
    Swag.assert(value == "desc")
}

func semaTest007()
{
    var value: maybe any = "desc"
    acceptNullableStringFromAny(assume cast(maybe string, value))
}
