#global namespace Crypto
#global #[Swag.Safety(.Overflow, false)]

// Size in bytes of one Argon2 memory block.
public const Argon2BlockSize = 1024

// Smallest salt Argon2 accepts, in bytes. RFC 9106 recommends sixteen.
public const Argon2MinSaltSize = 8

// Smallest tag Argon2 produces, in bytes.
public const Argon2MinTagSize = 4

private const Argon2Words        = Argon2BlockSize / #sizeof(u64)
private const Argon2SyncPoints   = 4
private const Argon2AddressCount = Argon2Words
private const Argon2Version      = 0x13
private const Argon2TypeId       = 2

// Cost parameters for one Argon2id derivation.
//
// The defaults follow the RFC 9106 second recommended option. These three values
// and the tag length are the whole reproducibility contract: store them next to
// the tag they produced, because raising a cost later must not invalidate what
// was already derived.
public struct Argon2Parameters
{
    public
    {
        memoryKib:   u32 = 65536     // Memory cost in kibibytes, at least eight times `parallelism`.
        iterations:  u32 = 3         // Number of passes over memory, at least one.
        parallelism: u32 = 4         // Number of independent lanes, at least one.
    }
}

#[Swag.Inline]
private func truncate32(value: u64)->u64 => value & 0xFFFF_FFFF

private alias Argon2Quad  = #simd [4] u64
private alias Argon2Order = #simd [8] u32
private const Argon2Quads = Argon2Words / 4

// Each pair of dword indices selects one complete qword.
private const Argon2Diagonal1: Argon2Order = [2, 3, 4, 5, 6, 7, 0, 1]
private const Argon2Diagonal2: Argon2Order = [4, 5, 6, 7, 0, 1, 2, 3]
private const Argon2Diagonal3: Argon2Order = [6, 7, 0, 1, 2, 3, 4, 5]

private const Argon2LowHalves:  Argon2Order = [0, 1, 2, 3, 8, 9, 10, 11]
private const Argon2HighHalves: Argon2Order = [4, 5, 6, 7, 12, 13, 14, 15]

#[Swag.Inline]
private func blamkaQuad(a, b: Argon2Quad)->Argon2Quad
{
    const LowHalf: Argon2Quad = [0xFFFF_FFFF, 0xFFFF_FFFF, 0xFFFF_FFFF, 0xFFFF_FFFF]
    let product = (a & LowHalf) * (b & LowHalf)
    return (a + b) + (product + product)
}

#[Swag.Inline]
private func mixQuad(a, b, c, d: *Argon2Quad)
{
    deref a = blamkaQuad(deref a, deref b)
    deref d = Swag.ror(deref d ^ deref a, 32_u8)
    deref c = blamkaQuad(deref c, deref d)
    deref b = Swag.ror(deref b ^ deref c, 24_u8)
    deref a = blamkaQuad(deref a, deref b)
    deref d = Swag.ror(deref d ^ deref a, 16_u8)
    deref c = blamkaQuad(deref c, deref d)
    deref b = Swag.ror(deref b ^ deref c, 63_u8)
}

#[Swag.Inline]
private func shuffleQuad!{Diagonal: u32}(value: Argon2Quad)->Argon2Quad
{
    const Order = Diagonal == 1 ? Argon2Diagonal1 : Diagonal == 2 ? Argon2Diagonal2 : Argon2Diagonal3
    return cast #bit (Argon2Quad, Swag.vecShuffle(cast #bit (Argon2Order, value), Order))
}

#[Swag.Inline]
private func joinHalves!{High: bool}(left, right: Argon2Quad)->Argon2Quad
{
    const Order = High ? Argon2HighHalves : Argon2LowHalves
    return cast #bit (Argon2Quad, Swag.vecShuffle2(cast #bit (Argon2Order, left), cast #bit (Argon2Order, right), Order))
}

#[Swag.Inline]
private func permuteQuad(a, b, c, d: *Argon2Quad)
{
    mixQuad(a, b, c, d)
    deref b = shuffleQuad!{1}(deref b)
    deref c = shuffleQuad!{2}(deref c)
    deref d = shuffleQuad!{3}(deref d)
    mixQuad(a, b, c, d)
    deref b = shuffleQuad!{3}(deref b)
    deref c = shuffleQuad!{2}(deref c)
    deref d = shuffleQuad!{1}(deref d)
}

#[Swag.Inline]
private func permuteQuadRow(block: [*] Argon2Quad)
{
    var a = block[0]
    var b = block[1]
    var c = block[2]
    var d = block[3]
    permuteQuad(ref a, ref b, ref c, ref d)
    block[0] = a
    block[1] = b
    block[2] = c
    block[3] = d
}

#[Swag.Inline]
private func permuteQuadColumns(block, left, right: [*] const Argon2Quad, target: [*] Argon2Quad, accumulate: bool)
{
    let row0 = block[0]
    let row1 = block[4]
    let row2 = block[8]
    let row3 = block[12]
    let row4 = block[16]
    let row5 = block[20]
    let row6 = block[24]
    let row7 = block[28]

    var a0 = joinHalves!{false}(row0, row1)
    var b0 = joinHalves!{false}(row2, row3)
    var c0 = joinHalves!{false}(row4, row5)
    var d0 = joinHalves!{false}(row6, row7)
    var a1 = joinHalves!{true}(row0, row1)
    var b1 = joinHalves!{true}(row2, row3)
    var c1 = joinHalves!{true}(row4, row5)
    var d1 = joinHalves!{true}(row6, row7)

    permuteQuad(ref a0, ref b0, ref c0, ref d0)
    permuteQuad(ref a1, ref b1, ref c1, ref d1)

    if accumulate
    {
        target[0]  ^= joinHalves!{false}(a0, a1) ^ left[0] ^ right[0]
        target[4]  ^= joinHalves!{true}(a0, a1) ^ left[4] ^ right[4]
        target[8]  ^= joinHalves!{false}(b0, b1) ^ left[8] ^ right[8]
        target[12] ^= joinHalves!{true}(b0, b1) ^ left[12] ^ right[12]
        target[16] ^= joinHalves!{false}(c0, c1) ^ left[16] ^ right[16]
        target[20] ^= joinHalves!{true}(c0, c1) ^ left[20] ^ right[20]
        target[24] ^= joinHalves!{false}(d0, d1) ^ left[24] ^ right[24]
        target[28] ^= joinHalves!{true}(d0, d1) ^ left[28] ^ right[28]
    }
    else
    {
        target[0]  = joinHalves!{false}(a0, a1) ^ left[0] ^ right[0]
        target[4]  = joinHalves!{true}(a0, a1) ^ left[4] ^ right[4]
        target[8]  = joinHalves!{false}(b0, b1) ^ left[8] ^ right[8]
        target[12] = joinHalves!{true}(b0, b1) ^ left[12] ^ right[12]
        target[16] = joinHalves!{false}(c0, c1) ^ left[16] ^ right[16]
        target[20] = joinHalves!{true}(c0, c1) ^ left[20] ^ right[20]
        target[24] = joinHalves!{false}(d0, d1) ^ left[24] ^ right[24]
        target[28] = joinHalves!{true}(d0, d1) ^ left[28] ^ right[28]
    }
}

// The segment scratch is replaced on every call. Address generation can alias
// the right input with the destination, so each output reads its matching inputs first.
private func compress(destination: [*] u64, x, y: [*] const u64, scratch: [*] Argon2Quad, accumulate: bool)
{
    let left   = cast([*] const Argon2Quad, x)
    let right  = cast([*] const Argon2Quad, y)
    let target = cast([*] Argon2Quad, destination)
    let state  = scratch

    for i in Argon2Quads
    {
        state[i] = left[i] ^ right[i]
    }

    for row in 8
    {
        permuteQuadRow(ref state[4 * row])
    }

    for columnPair in 4
    {
        permuteQuadColumns(state + columnPair, left + columnPair, right + columnPair, target + columnPair, accumulate)
    }
}

// RFC 9106 variable-length hash `H'`. BLAKE2b caps its digest at 64 bytes, so a
// longer request chains 64-byte digests and keeps 32 bytes of each.
private func variableHash(input: [..] const u8, destination: [..] u8) fail
{
    var prefix: [4] u8
    Math.writeLittleEndian!{u32}(ref prefix[0], cast(u32, destination.count))

    if destination.count <= Hash.Blake2bMaxDigestSize
    {
        var hash = try Hash.Blake2b.create(destination.count)
        hash.update(prefix)
        hash.update(input)
        try hash.finalize(destination)
        return
    }

    var current: [Hash.Blake2bMaxDigestSize] u8
    defer secureClear(current)

    var hash = try Hash.Blake2b.create(Hash.Blake2bMaxDigestSize)
    hash.update(prefix)
    hash.update(input)
    try hash.finalize(current)

    // Each full round contributes its first 32 bytes. The tail is hashed at its
    // exact length rather than truncated, because BLAKE2b binds the digest
    // length into its state and the two do not agree.
    const strideSize = Hash.Blake2bMaxDigestSize / 2
    var written = 0_u64
    while destination.count - written > Hash.Blake2bMaxDigestSize
    {
        Swag.memcpy(destination.buffer + written, ref current[0], strideSize)
        written += strideSize
        if destination.count - written > Hash.Blake2bMaxDigestSize
        {
            try Hash.Blake2b.compute(current, current)
        }
    }

    let remaining = destination.count - written
    var tail: [Hash.Blake2bMaxDigestSize] u8
    defer secureClear(tail)
    try Hash.Blake2b.compute(current, tail[0 until remaining])
    Swag.memcpy(destination.buffer + written, ref tail[0], remaining)
}

// Regenerates the block of pseudo-random addresses used by the data-independent passes.
//
// The address counter in `input` advances first, so each call yields the next block of addresses.
private func nextAddresses(addresses, input: [*] u64, zero: [*] const u64, scratch: [*] Argon2Quad)
{
    input[6] += 1
    compress(addresses, zero, input, scratch, false)
    compress(addresses, zero, addresses, scratch, false)
}

// A segment owns its destination blocks and scratch. References into other lanes only
// reach completed slices, so joining each slice makes those reads safe.
private func fillSegment(blocks: [*] u64, lanes, passes, segmentLength, laneLength, blockCount, pass, slice, lane: u64)
{
    var zero:      [Argon2Words] u64
    var input:     [Argon2Words] u64
    var addresses: [Argon2Words] u64
    var scratch:   [Argon2Quads] Argon2Quad
    defer secureClear(input)
    defer secureClear(addresses)
    defer secureClear(scratch)

    // Argon2id takes its addresses from a counter for the first half
    // of the first pass, and from the previous block afterwards.
    let independent = not pass and slice < Argon2SyncPoints / 2
    if independent
    {
        Swag.memset(ref input[0], 0, Argon2BlockSize)
        input[0] = pass
        input[1] = lane
        input[2] = slice
        input[3] = blockCount
        input[4] = passes
        input[5] = Argon2TypeId
    }

    let firstSlice = not pass and not slice
    let sliceStart = slice * segmentLength
    let laneStart  = lane * laneLength
    let firstStep  = firstSlice ? 2_u64 : 0_u64
    if firstSlice
    {
        nextAddresses(addresses.buffer, input.buffer, zero.buffer, scratch.buffer)
    }

    // During the first pass only earlier slices are visible in other lanes.
    // Later passes have all three previous slices available.
    let priorBlocks = pass ? laneLength - segmentLength : sliceStart
    let windowStart = pass and slice != Argon2SyncPoints - 1 ? sliceStart + segmentLength : 0
    let laneMask    = lanes - 1
    let powerOfTwo  = (lanes & laneMask) == 0

    let firstIndex = sliceStart + firstStep
    var current    = blocks + ((laneStart + firstIndex) * Argon2Words)
    var previous   = firstIndex ? current - Argon2Words : blocks + ((laneStart + laneLength - 1) * Argon2Words)
    for step in firstStep until segmentLength
    {
        var random: u64
        if independent
        {
            let address = step % Argon2AddressCount
            if address == 0
            {
                nextAddresses(addresses.buffer, input.buffer, zero.buffer, scratch.buffer)
            }

            random = addresses[address]
        }
        else
        {
            random = previous[0]
        }

        var referenceLane = lane
        if not firstSlice
        {
            let laneNumber = random >> 32
            referenceLane = powerOfTwo ? laneNumber & laneMask : laneNumber % lanes
        }

        // The RFC 9106 mapping squares the low word to bias references towards
        // recent blocks. The current lane may also use earlier blocks in this slice.
        let areaSize = referenceLane == lane ? priorBlocks + step - 1 : priorBlocks - (step ? 0 : 1)
        let low      = truncate32(random)
        let scaled   = (low * low) >> 32
        let relative = areaSize - 1 - ((areaSize * scaled) >> 32)
        var offset   = windowStart + relative
        if offset >= laneLength
        {
            offset -= laneLength
        }

        let reference = blocks + ((referenceLane * laneLength + offset) * Argon2Words)
        compress(current, previous, reference, scratch.buffer, pass != 0)
        previous = current
        current  += Argon2Words
    }
}

// Derives a key from `password` and `salt` with Argon2id, RFC 9106, and fills `destination` with it.
//
// Argon2id spends the first half of its first pass on data-independent
// addressing and everything after it on data-dependent addressing, which is what
// gives it both side-channel resistance and resistance to time-memory tradeoffs.
// It is the variant to choose unless an existing format demands another one.
//
// `salt` holds at least 8 bytes and should hold 16. `destination` holds at least
// 4 bytes. `parameters.memoryKib` is at least eight times `parameters.parallelism`,
// and the derivation allocates that many kibibytes.
// Fails with [[Core.Errors.BadParameterError]] when a password, salt, associated-data, or
// destination length exceeds Argon2's 32-bit fields.
//
// The same password, salt, parameters, and destination length always produce the
// same bytes, on every platform. Independent lanes share the runtime worker pool when
// their segments are large enough; the call joins them before returning or clearing memory.
//
// ```swag
// var salt: [16] u8
// try Crypto.randomBytes(salt)
//
// var key: [32] u8
// try Crypto.argon2id("correct horse battery staple", salt, {memoryKib: 65536, iterations: 3, parallelism: 4}, key)
// ```
public func argon2id(password, salt: [..] const u8, parameters: Argon2Parameters, destination: [..] u8) fail
{
    try argon2id(password, salt, "", "", parameters, destination)
}

// Derives a key with Argon2id like the first overload, also binding `secret` and `associatedData` into it.
//
// `secret` is the RFC 9106 key input: a value the verifier holds but the
// password database does not, at most 64 bytes. `associatedData` binds a context
// such as a user identifier. Both are optional, and both must be reproduced
// exactly to reproduce the tag.
public func argon2id(password, salt, secret, associatedData: [..] const u8, parameters: Argon2Parameters, destination: [..] u8) fail
{
    if password.count > Swag.U32.Max or
       salt.count > Swag.U32.Max or
       associatedData.count > Swag.U32.Max or
       destination.count > Swag.U32.Max
    {
        fail Errors.BadParameterError{"Argon2 byte lengths exceed the 32-bit limit"}
    }

    if destination.count < Argon2MinTagSize
    {
        fail Errors.BadParameterError{"Argon2 needs a tag of at least 4 bytes"}
    }

    if salt.count < Argon2MinSaltSize
    {
        fail Errors.BadParameterError{"Argon2 needs a salt of at least 8 bytes"}
    }

    if not parameters.parallelism or parameters.parallelism > 0xFF_FFFF
    {
        fail Errors.BadParameterError{"Argon2 needs 1 to 16777215 lanes"}
    }

    if not parameters.iterations
    {
        fail Errors.BadParameterError{"Argon2 needs at least one pass"}
    }

    if parameters.memoryKib < 8 * parameters.parallelism
    {
        fail Errors.BadParameterError{"Argon2 needs at least eight kibibytes of memory per lane"}
    }

    if secret.count > Hash.Blake2bMaxKeySize
    {
        fail Errors.BadParameterError{"Argon2 accepts a secret of at most 64 bytes"}
    }

    let lanes         = cast(u64, parameters.parallelism)
    let passes        = cast(u64, parameters.iterations)
    let segmentLength = cast(u64, parameters.memoryKib) / (Argon2SyncPoints * lanes)
    let laneLength    = segmentLength * Argon2SyncPoints
    let blockCount    = laneLength * lanes

    // The initial hash binds every parameter, so no two configurations can share
    // a derivation even with the same password and salt.
    var seed: [Hash.Blake2bMaxDigestSize] u8
    defer secureClear(seed)

    var initial = try Hash.Blake2b.create(Hash.Blake2bMaxDigestSize)
    var scalar: [4] u8
    Math.writeLittleEndian!{u32}(ref scalar[0], parameters.parallelism)
    initial.update(scalar)
    Math.writeLittleEndian!{u32}(ref scalar[0], cast(u32, destination.count))
    initial.update(scalar)
    Math.writeLittleEndian!{u32}(ref scalar[0], parameters.memoryKib)
    initial.update(scalar)
    Math.writeLittleEndian!{u32}(ref scalar[0], parameters.iterations)
    initial.update(scalar)
    Math.writeLittleEndian!{u32}(ref scalar[0], Argon2Version)
    initial.update(scalar)
    Math.writeLittleEndian!{u32}(ref scalar[0], Argon2TypeId)
    initial.update(scalar)
    Math.writeLittleEndian!{u32}(ref scalar[0], cast(u32, password.count))
    initial.update(scalar)
    initial.update(password)
    Math.writeLittleEndian!{u32}(ref scalar[0], cast(u32, salt.count))
    initial.update(scalar)
    initial.update(salt)
    Math.writeLittleEndian!{u32}(ref scalar[0], cast(u32, secret.count))
    initial.update(scalar)
    initial.update(secret)
    Math.writeLittleEndian!{u32}(ref scalar[0], cast(u32, associatedData.count))
    initial.update(scalar)
    initial.update(associatedData)
    try initial.finalize(seed)

    // Each block is written before it can be referenced in the first pass.
    let memorySize = blockCount * Argon2BlockSize
    let blocks     = cast([*] u64, Memory.alloc(memorySize))
    defer
    {
        secureClear(Swag.makeSlice(blocks, blockCount * Argon2Words))
        Memory.free(blocks, memorySize)
    }

    // The first two blocks of every lane come straight from the seed; everything
    // else is produced by the compression function.
    var origin: [Hash.Blake2bMaxDigestSize + 8] u8
    defer secureClear(origin)
    Swag.memcpy(ref origin[0], ref seed[0], Hash.Blake2bMaxDigestSize)
    for lane in lanes
    {
        for slot in 2
        {
            Math.writeLittleEndian!{u32}(ref origin[Hash.Blake2bMaxDigestSize], cast(u32, slot))
            Math.writeLittleEndian!{u32}(ref origin[Hash.Blake2bMaxDigestSize + 4], cast(u32, lane))
            let target = (lane * laneLength + slot) * Argon2Words
            try variableHash(origin, Swag.makeSlice(cast([*] u8, (blocks + target)), Argon2BlockSize))
        }
    }

    for pass in passes
    {
        for slice in Argon2SyncPoints
        {
            // The structured join is Argon2's slice boundary. No worker waits on a
            // sibling, and the owning memory stays alive until every lane is finished.
            parallel for |blocks, lanes, passes, segmentLength, laneLength, blockCount, pass, slice| lane in lanes
            {
                fillSegment(blocks, lanes, passes, segmentLength, laneLength, blockCount, pass, slice, lane)
            }
        }
    }

    // The tag folds the last block of every lane together.
    var final: [Argon2Words] u64
    defer secureClear(final)
    for i in Argon2Words
    {
        final[i] = blocks[((lanes - 1) * laneLength + laneLength - 1) * Argon2Words + cast(u64, i)]
    }

    for lane in lanes - 1
    {
        let last = (lane * laneLength + laneLength - 1) * Argon2Words
        for i in Argon2Words
        {
            final[i] ^= blocks[last + cast(u64, i)]
        }
    }

    try variableHash(Swag.makeSlice(cast([*] const u8, ref final[0]), Argon2BlockSize), destination)
}
