#global #[Swag.StrictSafety]

//! Format: PNG-style chunk framing shared by PNG, MNG, and JNG.
//! Role: Writes a big-endian size, chunk type and payload, and the CRC over the type and payload.

#global namespace Png

using Core

internal func writeFramedChunk(sink: *ByteSink, kind: [4] const u8, payload: [..] const u8, prefix: [..] const u8 = "") fail
    where ends any ConcatBuffer.firstBucket
    where ends sink.pending
    where ends sink.stream
{
    let length = prefix.count + payload.count
    try validateChunkLength(length)

    var crc: Hash.Crc32
    crc.update(kind)
    crc.update(prefix)
    crc.update(payload)

    try sink.writeBigEndian(cast(u32, length))
    try sink.write(kind)
    try sink.write(prefix)
    try sink.write(payload)
    try sink.writeBigEndian(crc.value())
}
