#global private
#global #[Swag.StrictSafety]

#test
{
    var total = 0
    for slope, idx in [(1, 1), (3, 1), (5, 1)]
    {
        total += slope.item0 * 10 + slope.item1 + cast(s32, idx)
    }

    Swag.require(total == 96)
}
