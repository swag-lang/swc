#global private

// Struct with impl: methods, chaining via pointer return, multiple impl blocks.

struct Vec2
{
    x: s32
    y: s32
}

#[Swag.Strict]
alias StructImplStrictVec2Ptr = *Vec2

impl Vec2
{
    mtd length2()->s32 => .x * .x + .y * .y

    mtd add(other: Vec2)->Vec2
    {
        return {x: .x + other.x, y: .y + other.y}
    }

    mtd scale(factor: s32)->Vec2
    {
        return {x: .x * factor, y: .y * factor}
    }

    mtd isZero()->bool => .x == 0 and .y == 0
}

// Basic method calls.
#test
{
    var v: Vec2 = Vec2{x: 3, y: 4}
    Swag.require(v.length2() == 25)
    Swag.require(not v.isZero())

    var z: Vec2 = Vec2{x: 0, y: 0}
    Swag.require(z.isZero())
}

// Method returning new struct, chained.
#test
{
    var a: Vec2 = Vec2{x: 1, y: 2}
    var b: Vec2 = Vec2{x: 3, y: 4}
    let result  = a.add(b).scale(2)
    Swag.require(result.x == 8)
    Swag.require(result.y == 12)
}

// Mutating method via pointer.
impl Vec2
{
    mtd negate()
    {
        .x = -.x
        .y = -.y
    }

    mtd addInPlace(other: Vec2)
    {
        .x += other.x
        .y += other.y
    }
}

#test
{
    var v: Vec2 = Vec2{x: 5, y: -3}
    v.negate()
    Swag.require(v.x == -5)
    Swag.require(v.y == 3)
}

#test
{
    var a: Vec2 = Vec2{x: 10, y: 20}
    var b: Vec2 = Vec2{x: 1, y: 2}
    a.addInPlace(b)
    a.addInPlace(b)
    Swag.require(a.x == 12)
    Swag.require(a.y == 24)
}

#test
{
    var v: Vec2 = Vec2{x: 6, y: 8}
    let p       = cast(StructImplStrictVec2Ptr, ref v)
    Swag.require(p.length2() == 100)
    p.negate()
    Swag.require(v.x == -6)
    Swag.require(v.y == -8)
}

// Struct with nested struct and methods accessing nested fields.
struct Circle
{
    center: Vec2
    radius: s32
}

impl Circle
{
    mtd area100()->s32
    {
        // Approximate pi*r^2 * 100 as 314*r^2
        return 314 * .radius * .radius
    }

    mtd translate(dx: s32, dy: s32)
    {
        .center.x += dx
        .center.y += dy
    }
}

#test
{
    var c: Circle = Circle{center: Vec2{x: 0, y: 0}, radius: 10}
    Swag.require(c.area100() == 31400)
    c.translate(5, 7)
    Swag.require(c.center.x == 5)
    Swag.require(c.center.y == 7)
}

// Method on struct with pointer field.
struct ListNode
{
    value: s32
    next:  maybe *ListNode
}

impl ListNode
{
    mtd count()->s32
    {
        var n   = 1
        var cur = .next
        while cur != null
        {
            n   += 1
            cur = cur.next
        }
        return n
    }
}

#test
{
    var c: ListNode = ListNode{value: 3, next: null}
    var b: ListNode = ListNode{value: 2, next: ref c}
    var a: ListNode = ListNode{value: 1, next: ref b}
    Swag.require(a.count() == 3)
    Swag.require(b.count() == 2)
    Swag.require(c.count() == 1)
}
