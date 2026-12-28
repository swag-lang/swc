#global private

// The post-RA loop hoist forwards a constant that a register is known to
// hold. In one round it erased a head reload as redundant, because the
// register still held the value, and also redirected the reload at the end of
// the body to another register. The head reload was then the only write that
// kept the value alive, so the next iteration multiplied by a stale value.

#[Swag.NoInline]
func mix(seed: u16)->u64
{
    var hash: u64 = 1
    for _ in 2
    {
        let high = cast #wrap (s32, seed) >> 19
        for _ in seed & 3
        {
            for i in 7_u8
            {
                var lanes: [8] f32
                hash = (hash ^ 5) * #wrap 1099511628211
                for lane in lanes
                {
                    hash = (hash ^ cast #wrap (u64, cast #bit (u32, lane))) * #wrap 1099511628211
                }
                hash = (hash ^ cast #wrap (u64, i)) * #wrap 1099511628211
            }

            for _ in (Swag.max(0_u32, cast #wrap (u32, seed)) & 15)
            {
                var words: [8] u16
                hash = (hash ^ 13) * #wrap 1099511628211
                hash = (hash ^ cast #wrap (u64, words[0])) * #wrap 1099511628211
                for word in words
                {
                    hash = (hash ^ cast #wrap (u64, word)) * #wrap 1099511628211
                }
                hash = (hash ^ cast #wrap (u64, high)) * #wrap 1099511628211
            }
        }
    }

    return hash
}

#test
{
    Swag.require(mix(52082) == 15894879348264585761)
}
