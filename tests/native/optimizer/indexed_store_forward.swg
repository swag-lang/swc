#global private
using Swag

// An indexed store answers a later load of the same element field. A store to
// another field of that element leaves it in place; a store through another
// pointer, which may name the same element, makes the field reload.

struct Cell
{
    a:     s32
    b:     s32
    speed: f32
    pos:   f32
}

#[Swag.Optimize(true), Swag.NoInline]
func update(cells: [*] Cell, other: [*] Cell, count: u64)
{
    for i in count
    {
        cells[i].b = cells[i].a + 1
        cells[i].a = 5
        let b = cells[i].b
        other[i].b   = 7
        cells[i].a   = cells[i].b + b
        cells[i].pos = cells[i].pos + cells[i].speed
        let pos = cells[i].pos
        other[i].pos   = 0.5
        cells[i].speed = cells[i].pos * pos
    }
}

func fill(cells: [*] Cell, count: u64)
{
    for i in count
    {
        cells[i] = {a: cast(s32, i), b: 0, speed: 2.0, pos: cast(f32, i)}
    }
}

#test
{
    var cells: [6] Cell
    var other: [6] Cell

    // Distinct arrays: every reload sees the value stored through `cells`.
    fill(ref cells[0], 6)
    update(ref cells[0], ref other[0], 6)
    for i in 6
    {
        let n = cast(s32, i)
        let p = cast(f32, i) + 2.0
        Swag.require(cells[i].b == n + 1)
        Swag.require(cells[i].a == 2 * n + 2)
        Swag.require(cells[i].pos == p)
        Swag.require(cells[i].speed == p * p)
        Swag.require(other[i].b == 7)
        Swag.require(other[i].pos == 0.5)
    }

    // The same array twice: the store through `other` replaces the field.
    fill(ref cells[0], 6)
    update(ref cells[0], ref cells[0], 6)
    for i in 6
    {
        let n = cast(s32, i)
        let p = cast(f32, i) + 2.0
        Swag.require(cells[i].b == 7)
        Swag.require(cells[i].a == n + 8)
        Swag.require(cells[i].pos == 0.5)
        Swag.require(cells[i].speed == 0.5 * p)
    }
}
