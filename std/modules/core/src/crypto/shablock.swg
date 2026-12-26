#global internal
#global namespace Hash
#global #[Swag.Safety(.Overflow, false)]
#global #[Swag.StrictSafety, Swag.NeverLocks]

// SHA-1 and SHA-256 consume 64-byte blocks and end with the same padding: a set bit, zeros, and the
// message length in bits as a big-endian word. `T` holds the `data` block, its `dataLength`, the
// `bitLength` of the blocks already consumed, and `transformBlocks`.

const ShaBlockSize = 64_u64

// A message of this size or more needs a second block for its length.
const ShaLengthOffset = 56_u64

#[Swag.Inline]
func updateShaBlocks!{T}(hash: *T, buffer: [..] const u8)
{
    var remaining = buffer.count
    if remaining == 0
    {
        return
    }

    var input = buffer
    if hash.dataLength
    {
        let copied = Math.min(remaining, ShaBlockSize - hash.dataLength)
        Slice.copy(hash.data[hash.dataLength until hash.dataLength + copied], input[until copied])
        hash.dataLength += cast(u32, copied)
        if hash.dataLength < ShaBlockSize
        {
            return
        }

        hash.transformBlocks(hash.data)
        hash.bitLength  += ShaBlockSize * 8
        hash.dataLength = 0
        input           = input[copied until]
        remaining       -= copied
    }

    let blocks = remaining / ShaBlockSize
    if blocks
    {
        let processed = blocks * ShaBlockSize
        hash.transformBlocks(input[until processed])
        hash.bitLength += processed * 8
        input          = input[processed until]
        remaining      -= processed
    }

    if remaining
    {
        Slice.copy(hash.data[until remaining], input)
        hash.dataLength = cast(u32, remaining)
    }
}

#[Swag.Inline]
func finalizeShaBlocks!{T}(hash: *T)
{
    hash.bitLength += hash.dataLength * 8
    hash.data[hash.dataLength] = 0x80
    var used = hash.dataLength + 1
    if used > ShaLengthOffset
    {
        Slice.clear(hash.data[used until ShaBlockSize])
        hash.transformBlocks(hash.data)
        used = 0
    }

    Slice.clear(hash.data[used until ShaLengthOffset])
    Math.writeBigEndian!{u64}(hash.data, ShaLengthOffset, hash.bitLength)
    hash.transformBlocks(hash.data)
}

// Hashes the end of `buffer` that fills no block. `padding` holds complete blocks, zero-filled.
#[Swag.Inline]
func appendShaPadding!{T}(hash: *T, buffer: [..] const u8, padding: [..] u8)
{
    let bytes = buffer.count % ShaBlockSize
    if bytes
    {
        Slice.copy(padding[until bytes], buffer[buffer.count - bytes until])
    }

    padding[bytes] = 0x80
    Math.writeBigEndian!{u64}(padding, padding.count - #sizeof(u64), buffer.count * 8)
    hash.transformBlocks(padding)
}

func appendShaDoublePadding!{T}(hash: *T, buffer: [..] const u8)
{
    var padding: [ShaBlockSize * 2] u8
    appendShaPadding(hash, buffer, padding)
}

// Hashes a whole message with a fresh `hash`, whose block is still zero-filled. Complete blocks are
// read in place, so only the final partial block is copied.
func computeShaBlocks!{T}(hash: *T, buffer: [..] const u8)
{
    let blocks = buffer.count / ShaBlockSize
    if blocks
    {
        hash.transformBlocks(buffer[until blocks * ShaBlockSize])
    }

    if buffer.count % ShaBlockSize < ShaLengthOffset
    {
        appendShaPadding(hash, buffer, hash.data)
    }
    else
    {
        appendShaDoublePadding(hash, buffer)
    }
}
