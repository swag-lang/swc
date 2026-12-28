#global private

// The loop region promotion keeps a 16-byte frame chunk in a register across a
// loop and loads it once before the loop. That load was addressed off the bare
// stack pointer, while the vector built lane by lane before the loop and read
// again after it is seen through the frame base: the passes looking for other
// readers of the frame slot missed the hoisted load, turned the lane stores and
// the later read into a register build, and the loop read stale memory.

#[Swag.NoInline]
func mix(a: u64, b: u64)->u64
{
    var la: [16] u8
    var lb: [16] u8
    for i in 16
    {
        la[i] = cast #wrap (u8, a >> (i * 3))
        lb[i] = cast #wrap (u8, b >> (i * 2))
    }

    var v = cast(#simd [16] u8, la)
    var w = cast(#simd [16] u8, lb)
    v[5] = w[4]
    for _ in 1
    {
        w = (w + v) ^ Swag.vecSplat(cast #wrap (u8, b))
    }

    let ra     = cast([16] u8, v)
    let rb     = cast([16] u8, w)
    var h: u64 = 1
    for e in rb
    {
        h = (h ^ cast(u64, e)) * #wrap 1099511628211
    }

    for e in ra
    {
        h = (h ^ cast(u64, e)) * #wrap 1099511628211
    }

    return h
}

#test
{
    Swag.require(mix(13629766285612355273, 2147483647) == 459471891492767461)
}
