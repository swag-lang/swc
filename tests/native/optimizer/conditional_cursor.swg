#global private

// Both reads of written occur inside the conditional block. Skipping the block
// must preserve the counter for the next selected element.
func compact(source, keep: [..] const u32, output: [..] u32)
{
    var written: u64
    for i in keep.count
    {
        if keep[i] != 0
        {
            output[written] = source[i]
            written         += 1
        }
    }
}

// The first read of rank is in the instruction that also writes it.
#[Swag.NoInline]
func ranks(keep: [..] const u32, output: [..] u32)
{
    var rank: u32
    for i in keep.count
    {
        if keep[i] != 0
        {
            rank      += 1
            output[i] = rank
        }
    }
}

#test
{
    var input, keep, output: [133] u32
    for i in input.count
    {
        input[i]  = cast(u32, i) * 317 + 11
        keep[i]   = i % 3 == 1 ? 0x8000_0000 : 0
        output[i] = 99
    }

    compact(input, keep, output)
    for i in output.count
    {
        Swag.require(output[i] == (i < 44 ? input[3 * i + 1] : 99))
    }
}

#test
{
    var keep, output: [133] u32
    for i in keep.count
    {
        keep[i] = i % 3 == 1 ? 0x8000_0000 : 0
    }

    ranks(keep, output)
    for i in 44
    {
        Swag.require(output[i * 3 + 1] == i + 1)
    }
}
