#global private

// A relocation onto the value it reads leaves that value intact. A plain aggregate copies its
// bits onto themselves, so no runtime guard is needed; a value with a post-move hook keeps the
// guard, since the hook must not run on a value that did not move.

struct RelocatePlain
{
    key:    u32
    weight: f32
    id:     u32
}

struct RelocateTracked
{
    value: s32
    moves: s32
}

impl RelocateTracked
{
    mtd opPostMove()
    {
        .moves += 1
    }
}

#[Swag.Inline]
func relocateSwap!{T}(x, y: *T)
{
    var tmp = #relocate deref x
    deref x = #relocate deref y
    deref y = #relocate tmp
}

#[Swag.Optimize(true), Swag.NoInline]
func swapPlain(values: [*] RelocatePlain, i, j: u64)
{
    relocateSwap(ref values[i], ref values[j])
}

#[Swag.Optimize(true), Swag.NoInline]
func relocateOnto(dst, src: *RelocatePlain)
{
    deref dst = #relocate deref src
}

#[Swag.Optimize(true), Swag.NoInline]
func swapTracked(x, y: *RelocateTracked)
{
    relocateSwap(x, y)
}

#test
{
    var values: [3] RelocatePlain = [{1, 1.5, 10}, {2, 2.5, 20}, {3, 3.5, 30}]
    swapPlain(values, 1, 1)
    Swag.require(values[1].key == 2 and values[1].weight == 2.5 and values[1].id == 20)
    swapPlain(values, 0, 2)
    Swag.require(values[0].key == 3 and values[0].id == 30)
    Swag.require(values[2].key == 1 and values[2].id == 10)
    Swag.require(values[1].key == 2)

    relocateOnto(ref values[0], ref values[0])
    Swag.require(values[0].key == 3 and values[0].weight == 3.5 and values[0].id == 30)

    var tracked = RelocateTracked{value: 7}
    swapTracked(ref tracked, ref tracked)
    Swag.require(tracked.value == 7)
}
