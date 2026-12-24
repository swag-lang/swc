#global private

struct A {}

interface I
{
    mtd A()->s32
}

impl I for A
{
    mtd A()->s32
    {
        return 0;
    }
}

namespace B {}

enum ARC { A, B }

interface I0 { mtd toto(); }
struct S0 {}

interface I1 { mtd toto(); }
struct T {}

struct U { t: T }
var gInterfaceTitiCalls:     s32
var gInterfaceImplTotoCalls: s32
impl T
{
    mtd toto(_: s32) {}
}

impl I1 for T
{
    mtd impl toto() { gInterfaceImplTotoCalls += 1 }
    func titi() { gInterfaceTitiCalls += 1 }
    mtd tata() { me.toto() }
    mtd tonton() { .toto() }
}

#test
{
    gInterfaceTitiCalls = 0
    T.I1.titi()
    Swag.require(gInterfaceTitiCalls == 1)
}

#test
{
    var a: A
    var i = cast(I, a)
    Swag.require(i.A() == 0)
}

#test
{
    var t: T
    var i = cast(I1, t)
    gInterfaceImplTotoCalls = 0
    i.toto()
    Swag.require(gInterfaceImplTotoCalls == 1)
}

// Interface declarations require 'mtd'.
interface IReset
{
    mtd set(val: f32)
    mtd reset()
}

#[Swag.Strict]
alias StrictIReset = IReset

struct Point2 { x, y: f32 }
struct Point3 { x, y, z: f32 }

impl IReset for Point2
{
    func impl set(me, val: f32)
    {
        me.x = val
        me.y = val + 1
    }

    mtd impl reset()
    {
        me.x, me.y = 0
    }
}

impl IReset for Point3
{
    mtd impl set(val: f32)
    {
        me.x = val
        me.y = val + 1
        me.z = val + 2
    }

    mtd impl reset()
    {
        me.x, me.y, me.z = 0
    }
}

// Cast to interface and call methods on multiple structs.
#test
{
    var pt2: Point2
    var pt3: Point3

    var itf = cast(IReset, pt2)
    itf.set(10)
    Swag.require(pt2.x == 10)
    Swag.require(pt2.y == 11)

    itf = cast(IReset, pt3)
    itf.set(10)
    Swag.require(pt3.x == 10)
    Swag.require(pt3.y == 11)
    Swag.require(pt3.z == 12)
    itf.reset()
    Swag.require(pt3.x == 0 and pt3.y == 0 and pt3.z == 0)
}

// Direct interface method access on instances.
#test
{
    var pt2: Point2
    var pt3: Point3

    pt2.IReset.set(10)
    Swag.require(pt2.x == 10 and pt2.y == 11)
    pt2.IReset.reset()
    Swag.require(pt2.x == 0 and pt2.y == 0)

    pt3.IReset.set(10)
    Swag.require(pt3.x == 10 and pt3.y == 11 and pt3.z == 12)
    pt3.IReset.reset()
    Swag.require(pt3.x == 0 and pt3.y == 0 and pt3.z == 0)
}

// Interface size, Swag.kindOf, .buffer.
#test
{
    var pt2: Point2
    var pt3: Point3
    var itf = cast(IReset, pt2)

    #assert(#sizeof(itf) == 2 * #sizeof(*void))

    itf = cast(IReset, pt2)
    Swag.require(Swag.kindOf(itf) == Point2)
    itf = cast(IReset, pt3)
    Swag.require(Swag.kindOf(itf) == Point3)

    itf = cast(IReset, pt2)
    Swag.require(itf.buffer == ref pt2)
    itf = cast(IReset, pt3)
    Swag.require(itf.buffer == ref pt3)
}

#test
{
    var pt2: Point2
    var raw = cast(IReset, pt2)
    let itf = deref cast(*const StrictIReset, (ref raw))
    Swag.require(Swag.kindOf(itf) == Point2)
}

func setThroughInterface(itf: IReset, value: f32)
{
    itf.set(value)
}

#test
{
    var pt2: Point2
    setThroughInterface(ref pt2, 7)
    Swag.require(pt2.x == 7)
    Swag.require(pt2.y == 8)
}

#test
{
    var pt2: Point2
    var ptr = ref pt2
    var itf = cast(IReset, ptr)
    itf.set(13)
    Swag.require(pt2.x == 13)
    Swag.require(pt2.y == 14)
    Swag.require(itf.buffer == ptr)
}
