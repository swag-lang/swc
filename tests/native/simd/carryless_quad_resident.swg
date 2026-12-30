#global private
#global #[Swag.Safety(.Overflow, false)]

alias State = [6, 8] u64
alias Words = [8] u64
alias Vec   = #simd [4] u64

func sampleState()->State
{
    var result: State
    for row in 6_u32
    {
        for word in 8_u32
        {
            result[row, word] = (row * 59 + word * 17 + 13) * 0xD6E8_FEB8_6659_FD93_u64
        }
    }

    let mask = cast([*] u8, ref result[5, 0])
    for index in 64
    {
        mask[index] = cast(u8, (index * 5 + 7) & 15) | (index % 5 == 0 ? 0x80_u8 : 0x30_u8)
    }

    return result
}

func foldReference(state: *State, input: [*] const u8, groups: u64)
{
    let mask    = cast([*] const u8, ref (deref state)[5, 0])
    let factors = cast(*const Words, ref (deref state)[4, 0])
    for group in groups
    {
        for lane in 4
        {
            let source = input + group * 256 + lane * 64
            var prepared: Words
            let words  = cast([*] u8, prepared.buffer)
            for index in 64
            {
                let selector = mask[index]
                let selected = (cast(u64, index) & ~15_u64) | cast(u64, selector & 15)
                words[index] = selector & 0x80 ? 0_u8 : source[selected]
            }

            let target = cast(*Words, ref (deref state)[lane, 0])
            Swag.vecCarrylessMul2XorQuad(target, factors, ref prepared, 0x00, 0x11)
        }
    }
}

func requireSame(actual, expected: *const State)
{
    for row in 6
    {
        for word in 8
        {
            Swag.require((deref actual)[row, word] == (deref expected)[row, word])
        }
    }
}

#test
{
    #static if #hastag("ResidentRequired")
    {
        Swag.require(Swag.hasCpuFeature(.CarrylessMultiplyShuffle512))
    }
    if not Swag.hasCpuFeature(.CarrylessMultiplyShuffle512)
    {
        return
    }

    var data: [32 * 256 + 64] u8
    for index in data.count
    {
        data[index] = cast(u8, (index * 73 + (index >> 8) * 17 + 59) & 0xFF)
    }

    for groups in [0_u64, 1, 2, 7, 32]
    {
        for offset in [0_u64, 1, 7, 31, 63]
        {
            let source   = data.buffer + offset
            var actual   = sampleState()
            var expected = actual
            foldReference(ref expected, source, groups)
            Swag.vecCarrylessMul2XorQuad(ref actual, source, groups)
            requireSame(ref actual, ref expected)
        }
    }

    var actual   = sampleState()
    var expected = actual
    let overlap  = cast([*] const u8, ref actual[0, 0])
    foldReference(ref expected, overlap, 1)
    Swag.vecCarrylessMul2XorQuad(ref actual, overlap, 1)
    requireSame(ref actual, ref expected)
}

#[Swag.Inline]
func foldWithLiveValues(state: *State, input: [*] const u8, groups: u64, source: *const Vec, output: *[6] u64)
{
    // The source may alias the first state row, so the load precedes the fold.
    let before = deref source
    let first  = (deref state)[1, 2]
    let second = (deref state)[3, 5]
    Swag.vecCarrylessMul2XorQuad(state, input, groups)
    let after = before ^ deref source
    (deref output)[0] = after[0]
    (deref output)[1] = after[1]
    (deref output)[2] = after[2]
    (deref output)[3] = after[3]
    (deref output)[4] = first ^ (deref state)[1, 2]
    (deref output)[5] = second ^ (deref state)[3, 5]
}

#[Swag.CallingConvention(.C), Swag.NoInline]
func foldSystemV(state: *State, input: [*] const u8, groups: u64, source: *const Vec, output: *[6] u64)
{
    foldWithLiveValues(state, input, groups, source, output)
}

#[Swag.CallingConvention(.WindowsX64), Swag.NoInline]
func foldWindows(state: *State, input: [*] const u8, groups: u64, source: *const Vec, output: *[6] u64)
{
    foldWithLiveValues(state, input, groups, source, output)
}

#test
{
    if not Swag.hasCpuFeature(.CarrylessMultiplyShuffle512)
    {
        return
    }

    var data: [3 * 256 + 31] u8
    for index in data.count
    {
        data[index] = cast(u8, (index * 19 + 7) & 0xFF)
    }

    let original = sampleState()
    var expected = original
    foldReference(ref expected, data.buffer + 31, 3)
    let expectedLive = [original[0, 0] ^ expected[0, 0], original[0, 1] ^ expected[0, 1],
                        original[0, 2] ^ expected[0, 2], original[0, 3] ^ expected[0, 3],
                        original[1, 2] ^ expected[1, 2], original[3, 5] ^ expected[3, 5]]

    var native  = original
    var windows = original
    var nativeLive, windowsLive: [6] u64
    foldSystemV(ref native, data.buffer + 31, 3, cast(*const Vec, ref native[0, 0]), ref nativeLive)
    foldWindows(ref windows, data.buffer + 31, 3, cast(*const Vec, ref windows[0, 0]), ref windowsLive)
    requireSame(ref native, ref expected)
    requireSame(ref windows, ref expected)
    for index in expectedLive.count
    {
        Swag.require(nativeLive[index] == expectedLive[index])
        Swag.require(windowsLive[index] == expectedLive[index])
    }
}

alias RawState = [5, 8] u64

func sampleRawState()->RawState
{
    let source = sampleState()
    var result: RawState
    for row in 5
    {
        for word in 8
        {
            result[row, word] = source[row, word]
        }
    }

    return result
}

func foldRawReference(state: *RawState, input: [*] const u8, groups: u64)
{
    let factors = cast(*const Words, ref (deref state)[4, 0])
    for group in groups
    {
        for lane in 4
        {
            let source = cast(*const Words, input + group * 256 + lane * 64)
            let target = cast(*Words, ref (deref state)[lane, 0])
            Swag.vecCarrylessMul2XorQuad(target, factors, source, 0x00, 0x11)
        }
    }
}

func requireSameRaw(actual, expected: *const RawState)
{
    for row in 5
    {
        for word in 8
        {
            Swag.require((deref actual)[row, word] == (deref expected)[row, word])
        }
    }
}

#[Swag.Inline]
func rawFoldWithLiveValues(state: *RawState, input: [*] const u8, groups: u64,
                           source: *const Vec, output: *[6] u64)
{
    let before = deref source
    let first  = (deref state)[1, 2]
    let second = (deref state)[3, 5]
    Swag.vecCarrylessMul2XorQuad(state, input, groups)
    let after = before ^ deref source
    (deref output)[0] = after[0]
    (deref output)[1] = after[1]
    (deref output)[2] = after[2]
    (deref output)[3] = after[3]
    (deref output)[4] = first ^ (deref state)[1, 2]
    (deref output)[5] = second ^ (deref state)[3, 5]
}

#[Swag.CallingConvention(.C), Swag.NoInline]
func rawFoldSystemV(state: *RawState, input: [*] const u8, groups: u64, source: *const Vec, output: *[6] u64)
{
    rawFoldWithLiveValues(state, input, groups, source, output)
}

#[Swag.CallingConvention(.WindowsX64), Swag.NoInline]
func rawFoldWindows(state: *RawState, input: [*] const u8, groups: u64, source: *const Vec, output: *[6] u64)
{
    rawFoldWithLiveValues(state, input, groups, source, output)
}

#test
{
    #static if #hastag("RawResidentRequired")
    {
        Swag.require(Swag.hasCpuFeature(.CarrylessMultiply512))
    }
    if not Swag.hasCpuFeature(.CarrylessMultiply512)
    {
        return
    }

    var input: [17 * 256 + 64] u8
    for index in input.count
    {
        input[index] = cast(u8, (index * 173 + (index >> 8) * 29 + 37) & 0xFF)
    }

    for groups in [0_u64, 1, 2, 17]
    {
        for offset in [0_u64, 1, 31, 63]
        {
            var actual   = sampleRawState()
            var expected = actual
            let source   = input.buffer + offset
            foldRawReference(ref expected, source, groups)
            Swag.vecCarrylessMul2XorQuad(ref actual, source, groups)
            requireSameRaw(ref actual, ref expected)
        }
    }

    let original = sampleRawState()
    var overlap  = original
    var expected = original
    foldRawReference(ref expected, cast([*] const u8, ref original[0, 0]) + 31, 1)
    Swag.vecCarrylessMul2XorQuad(ref overlap, cast([*] const u8, ref overlap[0, 0]) + 31, 1)
    requireSameRaw(ref overlap, ref expected)

    expected = original
    let source = input.buffer + 31
    foldRawReference(ref expected, source, 3)
    let expectedLive = [original[0, 0] ^ expected[0, 0], original[0, 1] ^ expected[0, 1],
                        original[0, 2] ^ expected[0, 2], original[0, 3] ^ expected[0, 3],
                        original[1, 2] ^ expected[1, 2], original[3, 5] ^ expected[3, 5]]

    var native  = original
    var windows = original
    var nativeLive, windowsLive: [6] u64
    rawFoldSystemV(ref native, source, 3, cast(*const Vec, ref native[0, 0]), ref nativeLive)
    rawFoldWindows(ref windows, source, 3, cast(*const Vec, ref windows[0, 0]), ref windowsLive)
    requireSameRaw(ref native, ref expected)
    requireSameRaw(ref windows, ref expected)
    for index in expectedLive.count
    {
        Swag.require(nativeLive[index] == expectedLive[index])
        Swag.require(windowsLive[index] == expectedLive[index])
    }
}
