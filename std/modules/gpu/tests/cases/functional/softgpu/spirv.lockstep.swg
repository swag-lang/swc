#global private
#global #[Swag.StrictSafety]

using Core

// The two buffers of a shader that a group runs.
func given()->[*] const u32 => Swag.Shader.readBuffer!{u32}(0, 0, 0)
func made()->[*] u32 => Swag.Shader.buffer!{u32}(0, 1, 0)

// Requires that a workgroup of ten invocations of `stage` writes the words `expected`.
func requireGroup(stage: *const Swag.ShaderCode, input, expected: [..] const u32, loc: Swag.SourceCodeLocation = #callerlocation)
{
    var module = expect Gpu.SoftGpu.Spirv.Module.parse(stage.words)
    let entry  = unwrap module.entry("main")
    var binds: Gpu.SoftGpu.TestBindings
    discard binds.addBuffer(0, 0, 0, input)
    let output = binds.addZeroBuffer(0, 1, 0, cast(u32, expected.count))
    let itf: Gpu.SoftGpu.Spirv.IBindings = ref binds
    module.runCompute(entry, itf, [1, 1, 1])
    for value, at in expected
    {
        let word = binds.word(output, cast(u32, at))
        Swag.require(word == value, Format.toString("word % is %, not %", at, word, value), loc)
    }
}

// A walk that the invocations of a group leave at different places: from inside a loop, from a case
// that falls into the next one, or at the end. Invocations that parted must meet again with the
// values of their own path.
#[Swag.Shader.Compute(10)]
func walkTwice()
{
    let at     = Swag.Shader.globalInvocationId().x
    let first  = walk(given()[at])
    let second = first > 5 ? walk(first) : first * 7
    made()[at] = first * 65536 + second
}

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

    requireGroup(Swag.shaderOf(walkTwice), input.toSlice(), expected.toSlice())
}

groupshared var Tickets: u32

#[Swag.Shader.Compute(10)]
func takeTickets()
{
    let at   = Swag.Shader.globalInvocationId().x
    var spin = 0_u32
    var n    = given()[at]
    while n > 0
    {
        spin += n
        n    -= 1
    }

    var ticket = 100_u32
    if (at & 1) == 0
    {
        ticket = Swag.Shader.atomicAdd(ref Tickets, 1)
    }

    made()[at] = ticket * 256 + spin
}

// The atomics of a group run in the order of the invocations, even when these parted before.
#test
{
    let input:    [10] u32 = [9, 0, 3, 1, 0, 7, 2, 2, 5, 4]
    var expected: Array!{u32}
    for i in 10_u32
    {
        let ticket = (i & 1) == 0 ? i / 2 : 100_u32
        expected.add(ticket * 256 + input[i] * (input[i] + 1) / 2)
    }

    requireGroup(Swag.shaderOf(takeTickets), input, expected.toSlice())
}
