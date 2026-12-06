#global private

struct A {}

impl A
{
    mtd toto(_: s32) {}
    mtd const titi(_: s32) {}
    func tata(me, _: s32) {}

    mtd titi()
    {
        me.toto(3)
        .toto(4)
    }
}

func semaTest001()
{
    var a: A
    a.toto(1)
    a.titi(10)
    var b: *A = ref a
    b.toto(2)
}

enum Direction
{
    North
    East
    South
    West
}

impl Direction
{
    func opposite(me)->Direction
    {
        using Direction
        switch #complete me
        {
        case .North: return South
        case .South: return North
        case .East:  return West
        case .West:  return East
        }
    }

    mtd isVertical()->bool
    {
        using Direction
        return me == North or me == South
    }

    mtd const constCode()->s32 => directionCode(me)
}

func directionCode(value: Direction)->s32 => value == .North ? 1 : 2

func semaTest002()
{
    var dir      = Direction.North
    let opposite = dir.opposite()
    let vertical = dir.isVertical()
    let code     = dir.constCode()
    #assert(#typeof(opposite) == Direction)
    #assert(#typeof(vertical) == bool)
    #assert(#typeof(code) == s32)
}

func invertUfcs(value: bool)->bool => not value

struct UfcsPoint
{
    x, y: s32
}

func setUfcsPoint(pt: *UfcsPoint, value: s32)
{
    pt.x, pt.y = value
}

func addUfcsPoint(pt: *UfcsPoint, dx: s32, dy: s32)
{
    pt.x += dx
    pt.y += dy
}

struct UfcsComplex
{
    real, imag: f32
}

func multiplyUfcs(c: *UfcsComplex, scalar: f32)
{
    c.real *= scalar
    c.imag *= scalar
}

func multiplyUfcs(c: *UfcsComplex, other: *UfcsComplex)
{
    let r = (c.real * other.real) - (c.imag * other.imag)
    let i = (c.real * other.imag) + (c.imag * other.real)
    c.real = r
    c.imag = i
}

func shadowedUfcsAdd(value: *u32, rhs: u32)
{
    deref value += rhs
}

func callShadowedUfcsAdd(shadowedUfcsAdd: u32)->u32
{
    var value = 1_u32
    value.shadowedUfcsAdd(shadowedUfcsAdd)
    return value
}

func semaTest003()
{
    let value = false
    #assert(#typeof(value.invertUfcs()) == bool)
}

func semaTest004()
{
    var pt: UfcsPoint
    pt.setUfcsPoint(10)
    pt.addUfcsPoint(1, 2)
}

func semaTest005()
{
    var c1 = UfcsComplex{2.0, 3.0}
    var c2 = UfcsComplex{4.0, 5.0}
    c1.multiplyUfcs(2.0)
    c1.multiplyUfcs(ref c2)
}

func semaTest006()
{
    let value = callShadowedUfcsAdd(2)
    #assert(#typeof(value) == u32)
}
