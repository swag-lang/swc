#global internal
#global namespace Hash
#global #[Swag.Safety(.Overflow, false)]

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

    var input = buffer.buffer
    if hash.dataLength
    {
        let copied = Math.min(remaining, ShaBlockSize - hash.dataLength)
        Swag.memcpy(hash.data.buffer + hash.dataLength, input, copied)
        hash.dataLength += cast(u32, copied)
        if hash.dataLength < ShaBlockSize
        {
            return
        }

        hash.transformBlocks(hash.data, 1)
        hash.bitLength  += ShaBlockSize * 8
        hash.dataLength = 0
        input           += copied
        remaining       -= copied
    }

    let blocks = remaining / ShaBlockSize
    if blocks
    {
        hash.transformBlocks(input, blocks)
        let processed = blocks * ShaBlockSize
        hash.bitLength += processed * 8
        input          += processed
        remaining      -= processed
    }

    if remaining
    {
        Swag.memcpy(hash.data.buffer, input, remaining)
        hash.dataLength = cast(u32, remaining)
    }
}

#[Swag.Inline]
func finalizeShaBlocks!{T}(hash: *T)
{
    hash.bitLength += hash.dataLength * 8
    let bytes = hash.data.buffer
    bytes[hash.dataLength] = 0x80
    var used = hash.dataLength + 1
    if used > ShaLengthOffset
    {
        Swag.memset(bytes + used, 0, ShaBlockSize - used)
        hash.transformBlocks(bytes, 1)
        used = 0
    }

    Swag.memset(bytes + used, 0, ShaLengthOffset - used)
    Math.writeBigEndian!{u64}(bytes + ShaLengthOffset, hash.bitLength)
    hash.transformBlocks(bytes, 1)
}

// Hashes the end of `buffer` that fills no block. `padding` is zero-filled and spans `blocks` blocks.
#[Swag.Inline]
func appendShaPadding!{T}(hash: *T, buffer: [..] const u8, padding: [*] u8, blocks: u64)
{
    let bytes = buffer.count % ShaBlockSize
    if bytes
    {
        Swag.memcpy(padding, buffer.buffer + (buffer.count - bytes), bytes)
    }

    padding[bytes] = 0x80
    Math.writeBigEndian!{u64}(padding + (blocks * ShaBlockSize - #sizeof(u64)), buffer.count * 8)
    hash.transformBlocks(padding, blocks)
}

func appendShaDoublePadding!{T}(hash: *T, buffer: [..] const u8)
{
    var padding: [ShaBlockSize * 2] u8
    appendShaPadding(hash, buffer, padding, 2)
}

// Hashes a whole message with a fresh `hash`, whose block is still zero-filled. Complete blocks are
// read in place, so only the final partial block is copied.
func computeShaBlocks!{T}(hash: *T, buffer: [..] const u8)
{
    let blocks = buffer.count / ShaBlockSize
    if blocks
    {
        hash.transformBlocks(buffer.buffer, blocks)
    }

    if buffer.count % ShaBlockSize < ShaLengthOffset
    {
        appendShaPadding(hash, buffer, hash.data, 1)
    }
    else
    {
        appendShaDoublePadding(hash, buffer)
    }
}
