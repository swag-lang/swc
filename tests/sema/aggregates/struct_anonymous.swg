#global private

func toto()->struct {x: s32, y: bool}
{
    return {x: 42, y: true}
}

func semaTest001()
{
    let s = toto()
    #assert(#typeof(s).kind == .Struct)
}

func semaTest002()
{
    var st1: struct { x: s32, y: s32 }
    let a = st1.x == 1
    discard a
    let b = st1.y == 2
    discard b
    #assert(#sizeof(st1) == 8)
}

func semaTest003()
{
    let s = toto()
    Swag.assert(s.x == 42)
    Swag.assert(s.y)
}

func semaTest004()
{
    let s = toto()
    discard s
    var t: struct { x: s32, y: bool }
    t.x = 1
    t.y = false
    Swag.assert(t.x == 1)
    Swag.assert(not t.y)
}
