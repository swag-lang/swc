#global internal
#global namespace Hash
#global #[Swag.StrictSafety, Swag.NeverLocks]

// BLAKE2b and BLAKE2s differ in their word and round count, and buffer, finish and write a digest the
// same way. `T` is one of the two sequences.

// Hashes a whole message with a sequence that was just started, then clears it.
#[Swag.Inline]
func computeBlake2!{T}(hash: *T, data: [..] const u8, destination: [..] u8)
{
    let blockSize = hash.buffer.count
    if data.count > blockSize
    {
        hash.update(data)
        finishBlake2(hash, destination)
        return
    }

    // A pending key block needs its own compression before a nonempty message.
    if hash.bufferCount
    {
        if not data.count
        {
            finishBlake2(hash, destination)
            return
        }

        hash.compress(hash.buffer, blockSize, false)
    }

    if data.count == blockSize
    {
        hash.compress(data, blockSize, true)
        writeBlake2Digest(hash, destination)
        return
    }

    if data.count
    {
        Slice.copy(hash.buffer[until data.count], data)
    }

    hash.bufferCount = data.count
    finishBlake2(hash, destination)
}

// Compresses the pending block as the last one, writes the digest and clears the sequence.
#[Swag.Inline]
func finishBlake2!{T}(hash: *T, destination: [..] u8)
{
    // A sequence that ends on a block boundary leaves the buffer full.
    Slice.clear(hash.buffer[hash.bufferCount until])
    hash.compress(hash.buffer, hash.bufferCount, true)
    writeBlake2Digest(hash, destination)
}

#[Swag.Inline]
func writeBlake2Digest!{T}(hash: *T, destination: [..] u8)
{
    #static if BIG_ENDIAN
    {
        for ref word in hash.state
        {
            deref word = Math.nativeToLittleEndian(deref word)
        }
    }

    Slice.copy(destination, Slice.asBytes(hash.state[until hash.state.count])[until hash.digestSize])
    hash.clear()
}
