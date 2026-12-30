#global #[Swag.StrictSafety]
#global namespace Crypto
#global #[Swag.Safety(.Overflow, false)]

// Size in bytes of one Argon2 memory block.
public const Argon2BlockSize = 1024

// Smallest salt Argon2 accepts, in bytes. RFC 9106 recommends sixteen.
public const Argon2MinSaltSize = 8

// Smallest tag Argon2 produces, in bytes.
public const Argon2MinTagSize = 4

private const Argon2Words      = Argon2BlockSize / #sizeof(u64)
private const Argon2SyncPoints = 4
private const Argon2Version    = 0x13_u32
private const Argon2TypeId     = 2_u32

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

// One block of the memory, with its words in the byte order of the target.
private alias Argon2Block = [Argon2Words] u64

// The shape of the memory, which holds the four slices one after the other, and in each slice one segment for each lane. A slice that the
// lanes fill together is then one range, apart from what they read of the other slices.
private struct Argon2Layout
{
    lanes:         u64
    passes:        u64
    segmentLength: u64
    laneLength:    u64
}

private impl Argon2Layout
{
    // Returns the position of the block `index` of a lane.
    mtd const position(lane, index: u64)->u64
    {
        // The memory cost fits in 32 bits, and so does every index of a lane.
        let slice = cast(u64, cast(u32, index) / cast(u32, .segmentLength))
        return (slice * .lanes + lane) * .segmentLength + (index - slice * .segmentLength)
    }
}

// What the lanes read together while they fill a slice: the slices before it and after it.
private struct Argon2Turn
{
    layout:        Argon2Layout
    pass, slice:   u64
    before, after: [..] const Argon2Block
}

private impl Argon2Turn
{
    // Returns the block `index` of `lane`, which `segment` holds when it is in the slice that this lane fills.
    #[Swag.Inline]
    mtd const block(segment: [..] const Argon2Block, lane, index: u64)->*const Argon2Block
        where result from .before
        where result from .after
        where result from segment
    {
        let position = .layout.position(lane, index)
        if position < .before.count
        {
            return ref .before[position]
        }

        let next = .before.count + .layout.lanes * .layout.segmentLength
        if position >= next
        {
            return ref .after[position - next]
        }

        return ref segment[index - .slice * .layout.segmentLength]
    }
}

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
private func permuteQuadRow(block: [..] Argon2Quad)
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
private func permuteQuadColumns(block: [..] const Argon2Quad, left, right: *const Argon2Block, target: *Argon2Block, first: u64, accumulate: bool)
{
    var a0 = joinHalves!{false}(block[first], block[first + 4])
    var b0 = joinHalves!{false}(block[first + 8], block[first + 12])
    var c0 = joinHalves!{false}(block[first + 16], block[first + 20])
    var d0 = joinHalves!{false}(block[first + 24], block[first + 28])
    var a1 = joinHalves!{true}(block[first], block[first + 4])
    var b1 = joinHalves!{true}(block[first + 8], block[first + 12])
    var c1 = joinHalves!{true}(block[first + 16], block[first + 20])
    var d1 = joinHalves!{true}(block[first + 24], block[first + 28])

    permuteQuad(ref a0, ref b0, ref c0, ref d0)
    permuteQuad(ref a1, ref b1, ref c1, ref d1)

    let rows = [
        joinHalves!{false}(a0, a1), joinHalves!{true}(a0, a1),
        joinHalves!{false}(b0, b1), joinHalves!{true}(b0, b1),
        joinHalves!{false}(c0, c1), joinHalves!{true}(c0, c1),
        joinHalves!{false}(d0, d1), joinHalves!{true}(d0, d1)]
    for row in cast(u32, rows.count)
    {
        let word  = (4 * row + first) * 4
        let mixed = rows[row] ^
                    Slice.loadAt!{Argon2Quad}(deref left, word) ^
                    Slice.loadAt!{Argon2Quad}(deref right, word)
        Slice.storeAt(deref target, word, accumulate ? Slice.loadAt!{Argon2Quad}(deref target, word) ^ mixed : mixed)
    }
}

// The segment scratch is replaced on every call. Address generation can alias
// the right input with the destination, so each output reads its matching inputs first.
private func compress(destination: *Argon2Block, left, right: *const Argon2Block, state: *[Argon2Quads] Argon2Quad, accumulate: bool)
{
    for i in Argon2Quads
    {
        (deref state)[i] = Slice.loadAt!{Argon2Quad}(deref left, i * 4) ^ Slice.loadAt!{Argon2Quad}(deref right, i * 4)
    }

    for row in 8
    {
        permuteQuadRow((deref state)[4 * row until 4 * row + 4])
    }

    for columnPair in 4
    {
        permuteQuadColumns(deref state, left, right, destination, columnPair, accumulate)
    }
}

private func hashNumber(hash: *Hash.Blake2b, value: u32)
{
    var bytes: [#sizeof(u32)] u8
    Math.writeLittleEndian(bytes, 0, value)
    hash.update(bytes)
}

// Hashes the size of `data`, then its bytes.
private func hashSized(hash: *Hash.Blake2b, data: [..] const u8)
{
    hashNumber(hash, cast(u32, data.count))
    hash.update(data)
}

// RFC 9106 variable-length hash `H'`. BLAKE2b caps its digest at 64 bytes, so a
// longer request chains 64-byte digests and keeps 32 bytes of each.
private func variableHash(input: [..] const u8, destination: [..] u8) fail
{
    var hash = try Hash.Blake2b.create(Math.min(destination.count, cast(u64, Hash.Blake2bMaxDigestSize)))
    hashNumber(ref hash, cast(u32, destination.count))
    hash.update(input)
    if destination.count <= Hash.Blake2bMaxDigestSize
    {
        try hash.finalize(destination)
        return
    }

    var current: [Hash.Blake2bMaxDigestSize] u8
    defer secureClear(current)
    try hash.finalize(current)

    // Each full round contributes its first 32 bytes. The tail is hashed at its
    // exact length rather than truncated, because BLAKE2b binds the digest
    // length into its state and the two do not agree.
    const StrideSize = Hash.Blake2bMaxDigestSize / 2
    var remaining = destination
    for
    {
        Slice.copy(remaining[until StrideSize], current[until StrideSize])
        remaining = remaining[StrideSize to]
        if remaining.count <= Hash.Blake2bMaxDigestSize
        {
            break
        }

        try Hash.Blake2b.compute(current, current)
    }

    try Hash.Blake2b.compute(current, remaining)
}

// Regenerates the block of pseudo-random addresses used by the data-independent passes.
//
// The address counter in `input` advances first, so each call yields the next block of addresses.
private func nextAddresses(addresses, input: *Argon2Block, zero: *const Argon2Block, scratch: *[Argon2Quads] Argon2Quad)
{
    (deref input)[6] += 1
    compress(addresses, zero, input, scratch, false)
    compress(addresses, zero, addresses, scratch, false)
}

// Fills the slice `slice` of every lane, one lane per task.
private func fillSlice(blocks: [..] Argon2Block, layout: *const Argon2Layout, pass, slice: u64)
    where lends blocks
{
    // The structured join is Argon2's slice boundary. No worker waits on a
    // sibling, and the owning memory stays alive until every lane is finished.
    let sliceSize = layout.lanes * layout.segmentLength
    let start     = Swag.splitAt(blocks, slice * sliceSize)
    let end       = Swag.splitAt(start.after, sliceSize)
    let segments  = Swag.partsOf(end.before, layout.segmentLength)
    var turn      = Argon2Turn{deref layout, pass, slice, start.before, end.after}
    parallel for |ref turn, segments| lane in segments.count()
    {
        let segment = segments[lane]
        fillSegment(ref turn, segment, lane)
    }
}

// A segment owns its destination blocks and scratch. References into other lanes only
// reach completed slices, so joining each slice makes those reads safe.
private func fillSegment(turn: *const Argon2Turn, segment: [..] Argon2Block, lane: u64)
{
    let {lanes, passes, segmentLength, laneLength} = turn.layout
    let pass  = turn.pass
    let slice = turn.slice
    var zero:      Argon2Block
    var input:     Argon2Block
    var addresses: Argon2Block
    var scratch:   [Argon2Quads] Argon2Quad
    defer secureClear(input)
    defer secureClear(addresses)
    defer secureClear(scratch)

    // Argon2id takes its addresses from a counter for the first half
    // of the first pass, and from the previous block afterwards.
    let independent = not pass and slice < Argon2SyncPoints / 2
    if independent
    {
        input[0] = pass
        input[1] = lane
        input[2] = slice
        input[3] = lanes * laneLength
        input[4] = passes
        input[5] = Argon2TypeId
    }

    let firstSlice = not pass and not slice
    let sliceStart = slice * segmentLength
    let firstStep  = firstSlice ? 2_u64 : 0_u64
    if firstSlice
    {
        nextAddresses(ref addresses, ref input, ref zero, ref scratch)
    }

    // During the first pass only earlier slices are visible in other lanes.
    // Later passes have all three previous slices available.
    let priorBlocks = pass ? laneLength - segmentLength : sliceStart
    let windowStart = pass and slice != Argon2SyncPoints - 1 ? sliceStart + segmentLength : 0
    let laneMask    = lanes - 1
    let powerOfTwo  = (lanes & laneMask) == 0

    let firstIndex = sliceStart + firstStep
    var previous   = (firstIndex ? firstIndex : laneLength) - 1
    for step in firstStep until segmentLength
    {
        var random: u64
        if independent
        {
            let address = step % Argon2Words
            if address == 0
            {
                nextAddresses(ref addresses, ref input, ref zero, ref scratch)
            }

            random = addresses[address]
        }
        else
        {
            random = (deref turn.block(segment, lane, previous))[0]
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

        compress(ref segment[step], turn.block(segment, lane, previous), turn.block(segment, referenceLane, offset), ref scratch, pass != 0)
        previous = sliceStart + step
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
    let segmentLength = cast(u64, parameters.memoryKib) / (Argon2SyncPoints * lanes)
    let laneLength    = segmentLength * Argon2SyncPoints
    let blockCount    = laneLength * lanes

    // The initial hash binds every parameter, so no two configurations can share
    // a derivation even with the same password and salt.
    var initial = try Hash.Blake2b.create(Hash.Blake2bMaxDigestSize)
    for value in [parameters.parallelism, cast(u32, destination.count), parameters.memoryKib,
                  parameters.iterations, Argon2Version, Argon2TypeId]
    {
        hashNumber(ref initial, value)
    }

    hashSized(ref initial, password)
    hashSized(ref initial, salt)
    hashSized(ref initial, secret)
    hashSized(ref initial, associatedData)

    // The seed is followed by a slot and a lane number to derive the first blocks.
    const SeedSize = Hash.Blake2bMaxDigestSize
    var origin: [SeedSize + 8] u8
    defer secureClear(origin)
    try initial.finalize(origin[until SeedSize])

    // Each block is written before it can be referenced in the first pass.
    var memory: Array!{Argon2Block}
    memory.reserve(blockCount)
    #[Swag.Trusted("The first pass writes every block before the reference to it that follows")]
    {
        discard memory.emplaceSlice(blockCount)
    }

    let blocks = memory.toSlice()
    defer secureClear(blocks)

    // The first two blocks of every lane come straight from the seed; everything
    // else is produced by the compression function.
    let layout = Argon2Layout{lanes, parameters.iterations, segmentLength, laneLength}
    for lane in lanes
    {
        for slot in 2
        {
            Math.writeLittleEndian!{u32}(origin, SeedSize, cast(u32, slot))
            Math.writeLittleEndian!{u32}(origin, SeedSize + 4, cast(u32, lane))
            try variableHash(origin, Slice.asMutableBytes(blocks[layout.position(lane, slot)]))
        }
    }

    for pass in parameters.iterations
    {
        for slice in Argon2SyncPoints
        {
            fillSlice(blocks, ref layout, pass, cast(u64, slice))
        }
    }

    // The tag folds the last block of every lane together.
    var final: [Argon2Words] u64
    defer secureClear(final)
    for lane in lanes
    {
        let last = layout.position(lane, laneLength - 1)
        for i in Argon2Words
        {
            final[i] ^= blocks[last][i]
        }
    }

    try variableHash(Slice.asBytes(final), destination)
}
