#global private

func toto()->struct {x: s32, y: bool}
{
    return {x: 42, y: true}
}

#test
{
    let s = toto()
    #assert(#typeof(s).kind == .Struct)
    Swag.require(s.x == 42)
    Swag.require(s.y)
}

#test
{
    var st1: struct { x: s32, y: s32 }
    let a = st1.x == 1
    discard a
    let b = st1.y == 2
    discard b
    #assert(#sizeof(st1) == 8)
    Swag.require(st1.x == 0)
    Swag.require(st1.y == 0)
}

#test
{
    let s = toto()
    Swag.require(s.x == 42)
    Swag.require(s.y)
}

#test
{
    let s = toto()
    discard s
    var t: struct { x: s32, y: bool }
    t.x = 1
    t.y = false
    Swag.require(t.x == 1)
    Swag.require(not t.y)
}
