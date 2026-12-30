#global #[Swag.StrictSafety]
#global private

using Swag, Core

// A flattened tree must reach the leaf that the coded tree reaches, for every plane and group.
#test
{
    const Inner = 200_u32
    var seed = 12345_u32
    let next = func|ref seed|(limit: u32)->u32
    {
        seed = (seed * #wrap 1664525) + #wrap 1013904223
        return (seed >> 8) % limit
    }

    // Nodes follow the order of the file: the two children of a node come after every pending node.
    var plan:   Jxl.ResidualPlan
    var todo = 1_u32
    var inner:  u32
    var leaves: u32
    while todo
    {
        todo -= 1
        if inner < Inner and (inner < 20 or next(8))
        {
            let child = cast(u32, plan.nodes.count) + todo + 1
            plan.nodes.add({property: 1 + next(Jxl.PropertyCount), child: child, split: cast(s32, next(9)) - 4})
            inner += 1
            todo  += 2
            continue
        }

        plan.nodes.add({context: leaves, predictor: 5, multiplier: 1})
        leaves += 1
    }

    for channel in 3_s32
    {
        for group in 4_s32
        {
            let tree = plan.flatten(channel, group)
            for _ in 200
            {
                var properties: [Jxl.PropertyCount] s32
                for ref value in properties
                {
                    deref value = cast(s32, next(11)) - 5
                }

                properties[0] = channel
                properties[1] = group
                let expected = Jxl.predictionFor(ref plan, ref properties)
                let index    = Jxl.predictionIn(tree.nodes.toSlice(), ref properties)
                Swag.require(plan.nodes[index].context == expected.context)
            }
        }
    }
}

// A size that a two-bit choice selects must fit in 32 bits, whatever its offset.
#test
{
    const Tiers = [Jxl.Tier{offset: 1, width: 32}, Jxl.Tier{offset: 2, width: 32}, Jxl.Tier{offset: 1, width: 8}, {}]
    let ones: [8] u8 = [0xFC, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]
    var input = Jxl.BitInput{source: ones}
    requireError(try input.tier(Tiers), Errors.InvalidFormatError)

    let narrow: [2] u8 = [0xFE, 0xFF]
    input = Jxl.BitInput{source: narrow}
    Swag.require(expect input.tier(Tiers) == 256)
}
