#global private

using Compress, Swag

// Generated with Python's zlib and an RFC 1952 header containing all optional fields.
const ReferenceMember: [?] u8 = [
    0x1F, 0x8B, 0x08, 0x1E, 0x00, 0x00, 0x00, 0x00, 0x00, 0xFF, 0x06, 0x00, 0x58, 0x59,
    0x02, 0x00, 0x41, 0x42, 0x73, 0x61, 0x6D, 0x70, 0x6C, 0x65, 0x00, 0x63, 0x6F, 0x6D,
    0x6D, 0x65, 0x6E, 0x74, 0x00, 0x2F, 0x54, 0x0B, 0x72, 0x73, 0x56, 0x30, 0xB4, 0x34,
    0x35, 0x52, 0x28, 0x49, 0x2D, 0x2E, 0x51, 0x28, 0x48, 0xAC, 0xCC, 0xC9, 0x4F, 0x4C,
    0xE1, 0x02, 0x00, 0x25, 0xC0, 0x7B, 0x57, 0x16, 0x00, 0x00, 0x00]

const ReferenceText = "RFC 1952 test payload\n"

#test
{
    var gzip: Gzip
    let decoded = expect gzip.decompress(ReferenceMember)
    Swag.require(Slice.equals(decoded.toSlice(), cast([..] const u8, ReferenceText)))

    for size in ReferenceMember.count
    {
        var error: Swag.Error
        discard catch gzip.decompress(ReferenceMember[until size]) into error
        Swag.require(error.value() is Errors.InvalidFormatError)
    }
}

#test
{
    var gzip:   Gzip
    var member: Array!{u8}
    member.add(ReferenceMember)

    // Corrupt the magic, method, reserved flags, header CRC, content CRC, and ISIZE.
    for index in [1_u64, 2, 3, 33, ReferenceMember.count - 8, ReferenceMember.count - 4]
    {
        member[index] ^= 0x20
        var error: Swag.Error
        discard catch gzip.decompress(member.toSlice()) into error
        Swag.require(error.value() is Errors.InvalidFormatError)
        member[index] ^= 0x20
    }
}

#test
{
    var gzip:    Gzip
    let empty = expect gzip.compress("", .NoCompression)
    let last  = expect gzip.compress("tail", .BestSpeed)
    var members: Array!{u8}
    members.add(ReferenceMember)
    members.add(empty.toSlice())
    members.add(last.toSlice())

    const Expected = "RFC 1952 test payload\ntail"
    var output: [Expected.count + 2] u8
    output[0] = 79
    output[output.count - 1] = 93
    let destination = output[1 until output.count - 1]
    let written     = expect gzip.decompressInto(destination, members.toSlice())
    Swag.require(written == Expected.count)
    Swag.require(Slice.equals(destination, cast([..] const u8, Expected)))
    Swag.require(output[0] == 79 and output[output.count - 1] == 93)
    let decodedEmpty = expect gzip.decompress(empty.toSlice(), maxOutputSize: 0)
    Swag.require(decodedEmpty.count == 0)

    var intoError: Swag.Error
    discard catch gzip.decompressInto(destination[until destination.count - 1], members.toSlice()) into intoError
    Swag.require(intoError.value() is Errors.UnsupportedFormatError)
    Swag.require(output[0] == 79 and output[output.count - 1] == 93)
}

#test
{
    var gzip:    Gzip
    let compressed = expect gzip.compress(ReferenceText)
    var members: Array!{u8}
    members.add(compressed.toSlice())
    members.add(compressed.toSlice())
    var result: Array!{u8}
    result.add(cast([..] const u8, "prefix"))

    var limitError: Swag.Error
    catch gzip.decompress(ref result, members.toSlice(), maxOutputSize: ReferenceText.count) into limitError
    Swag.require(limitError.value() is Errors.UnsupportedFormatError)
    Swag.require(Slice.equals(result.toSlice(), cast([..] const u8, "prefix")))

    members[members.count - 8] ^= 0x80
    var checksumError: Swag.Error
    catch gzip.decompress(ref result, members.toSlice()) into checksumError
    Swag.require(checksumError.value() is Errors.InvalidFormatError)
    Swag.require(Slice.equals(result.toSlice(), cast([..] const u8, "prefix")))

    var overlapError: Swag.Error
    discard catch gzip.decompressInto(members.toSlice(), members.toSlice()) into overlapError
    Swag.require(overlapError.value() is Errors.BadParameterError)
}

#test
{
    var data: Array!{u8}
    data.resize(4 * 1024 * 1024 + 53)
    for index in data.count
    {
        data[index] = cast(u8, (index >> 6) % 97)
    }

    var gzip: Gzip
    let serial = expect gzip.compress(data.toSlice(), .BestSpeed)
    let packed = expect gzip.compressParallel(data.toSlice(), .BestSpeed)
    let plain  = expect gzip.decompress(packed.toSlice(), maxOutputSize: data.count)
    Swag.require(Slice.equals(plain.toSlice(), data.toSlice()))
    Swag.require(Slice.equals(serial.toSlice(), packed.toSlice()) == (Swag.workerCount() <= 1))

    let chunk     = data.toSlice()[until 65553]
    let small     = expect gzip.compressParallel(chunk)
    let reference = expect gzip.compress(chunk)
    Swag.require(Slice.equals(small.toSlice(), reference.toSlice()))

    var scratch: Swag.ScratchAllocator
    scratch.setCapacity(4096, unwrap Swag.getContext().allocator)
    defer scratch.release()
    let allocator: Swag.IAllocator = ref scratch
    Memory.withAllocator(allocator)
    {
        let fallback = expect gzip.compressParallel(data.toSlice(), .BestSpeed)
        Swag.require(Slice.equals(fallback.toSlice(), serial.toSlice()))
    }
}

// A member read reports the exact encoded span, with metadata relative to the supplied slice.
#test
{
    var gzip:    Gzip
    let last = expect gzip.compress("tail")
    var members: Array!{u8}
    members.add(ReferenceMember)
    members.add(last.toSlice())

    var result: Array!{u8}
    let first = expect gzip.decompressMember(ref result, members.toSlice(), maxHeaderSize: 35)
    Swag.require(first.encodedSize == ReferenceMember.count)
    Swag.require(first.compressedOffset == 35 and first.compressedSize + 43 == first.encodedSize)
    Swag.require(first.nameOffset == 18 and first.nameSize == 6 and first.crc32 == 0x577B_C025)
    Swag.require(Slice.equals(members.toSlice()[first.nameOffset until first.nameOffset + first.nameSize], cast([..] const u8, "sample")))

    let rest = expect gzip.decompressMember(ref result, members.toSlice()[first.encodedSize to], maxOutputSize: 4)
    Swag.require(rest.encodedSize == last.count and rest.compressedOffset == 10 and rest.nameSize == 0)
    Swag.require(Slice.equals(result.toSlice(), cast([..] const u8, "RFC 1952 test payload\ntail")))

    var headerError: Swag.Error
    discard catch gzip.decompressMember(ref result, members.toSlice(), maxHeaderSize: 34) into headerError
    Swag.require(headerError.value() is Errors.InvalidFormatError)
    Swag.require(result.count == ReferenceText.count + 4)

    members[members.count - 8] ^= 1
    var checksumError: Swag.Error
    discard catch gzip.decompressMember(ref result, members.toSlice()[first.encodedSize to]) into checksumError
    Swag.require(checksumError.value() is Errors.InvalidFormatError)
    Swag.require(Slice.equals(result.toSlice(), cast([..] const u8, "RFC 1952 test payload\ntail")))
}

// A probe can recover decoded bytes when the compressed block or trailer is still unavailable.
#test
{
    var gzip: Gzip
    let expected = expect gzip.peekMember(ReferenceMember[until ReferenceMember.count - 11], 12)
    Swag.require(cast(string, expected.toSlice()) == "RFC 1952 tes")

    var bytes: [8192] u8
    for ref byte in bytes
    {
        deref byte = 'a'_u8
    }

    let stored = expect gzip.compress(bytes, .NoCompression)
    let prefix = expect gzip.peekMember(stored.toSlice()[until 64], 24)
    Swag.require(prefix.count == 24 and prefix[0] == 'a' and prefix[23] == 'a')
    let decoded = expect gzip.decompress(stored.toSlice())
    Swag.require(decoded.count == bytes.count)
}
