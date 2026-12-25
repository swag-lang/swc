#global private

using Core

// Requires that a workgroup of ten invocations running `text` writes the words `expected`.
func requireGroup(text: string, input, expected: [..] const u32, loc: Swag.SourceCodeLocation = #callerlocation)
{
    var source: String = """

        #version 460
        layout(local_size_x = 10) in;
        layout(std430, binding = 0) readonly buffer Input { uint i[]; };
        layout(std430, binding = 1) buffer Output { uint o[]; };


        """
    source += text
    let words  = expect compileGlsl(source, optimization: .Performance)
    let actual = runGlslWords(words.toSlice(), input, cast(u32, expected.count), loc)
    SoftGpu.requireWords(actual.toSlice(), expected, loc)
}

// A walk that the invocations of a group leave at different places: from inside a loop, from a case
// that falls into the next one, or at the end. Invocations that parted must meet again with the
// values of their own path.
const WalkText = """

    uint walk(uint value)
    {
    uint steps = 0u;
    while (value != 1u)
    {
    if (steps > 40u)
    return 1000u + value;
    steps++;
    if ((value & 1u) == 0u)
    {
    value >>= 1;
    continue;
    }
    switch (value % 5u)
    {
    case 0u: value += 2u;
    case 1u: value = value * 3u + 1u; break;
    case 2u: return 2000u + steps;
    default: value = value * 3u + 1u;
    }
    }
    return steps;
    }

    void main()
    {
    uint at = gl_GlobalInvocationID.x;
    uint first = walk(i[at]);
    uint second = first > 5u ? walk(first) : first * 7u;
    o[at] = first * 65536u + second;
    }

    """

func walk(start: u32)->u32
{
    var value = start
    var steps = 0_u32
    while value != 1
    {
        if steps > 40
        {
            return 1000 + value
        }

        steps += 1
        if (value & 1) == 0
        {
            value >>= 1
            continue
        }

        if value % 5 == 2
        {
            return 2000 + steps
        }

        if value % 5 == 0
        {
            value += 2
        }

        value = value * 3 + 1
    }

    return steps
}

#test
{
    var input:    Array!{u32}
    var expected: Array!{u32}
    for i in 10_u32
    {
        let seed   = i * 13 + 1
        let first  = walk(seed)
        let second = first > 5 ? walk(first) : first * 7
        input.add(seed)
        expected.add(first * 65536 + second)
    }

    requireGroup(WalkText, input.toSlice(), expected.toSlice())
}

// The atomics of a group run in the order of the invocations, even when these parted before.
#test
{
    const Text = """

        shared uint tickets;

        void main()
        {
        uint at = gl_GlobalInvocationID.x;
        uint spin = 0u;
        for (uint n = i[at]; n > 0u; --n)
        spin += n;
        uint ticket = 100u;
        if ((at & 1u) == 0u)
        ticket = atomicAdd(tickets, 1u);
        o[at] = ticket * 256u + spin;
        }

        """
    let input:    [10] u32 = [9, 0, 3, 1, 0, 7, 2, 2, 5, 4]
    var expected: Array!{u32}
    for i in 10_u32
    {
        let ticket = (i & 1) == 0 ? i / 2 : 100_u32
        expected.add(ticket * 256 + input[i] * (input[i] + 1) / 2)
    }

    requireGroup(Text, input, expected.toSlice())
}
