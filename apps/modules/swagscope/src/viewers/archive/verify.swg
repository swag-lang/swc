#global internal
#global namespace Viewers.Archive

using Core

private const VerifyChunk       = 64 * 1024_u64
private const VerifyDetailLimit = 256_u64
private const VerifyScratch     = 256 * 1024_u64
private const VerifyByteLimit   = 1024 * 1024 * 1024_u64

// An optional observer returns false to cancel the check after a decoded chunk.
alias VerifyProgress = func||(u64)->bool

enum VerificationState
{
    None
    Verified
    Damaged
    Unsupported
    Unreadable
    Limit
}

struct MemberVerification
{
    state:  VerificationState
    detail: String
    range:  MemberRange
}

struct VerificationReport
{
    entries:  Array!{MemberVerification}
    verified: u64
    other:    u64
}

// A compact listing snapshot keeps the worker independent of Explorer navigation.
struct VerificationRequest
{
    version:   File.Version
    supported: bool
    entries:   Array!{VerificationEntry}
}

struct VerificationEntry
{
    localOffset:      u64
    framing:          ZipFraming
    compressedSize:   u64
    uncompressedSize: u64
    crc32:            u32
    flags:            u16
    method:           u16
    isDirectory:      bool
}

impl Zip
{
    mtd const verificationRequest()->VerificationRequest
    {
        var result: #returntype
        result.version   = .sourceVersion
        result.supported = .hasZipDirectory
        result.entries.reserve(.entries.count)
        for ref entry in .entries
        {
            result.entries.add({entry.localOffset, entry.framing, entry.compressedSize, entry.uncompressedSize,
                                entry.crc32, entry.flags, entry.method, entry.isDirectory or entry.converted})
        }

        return result
    }

    mtd const verify(fileName: string, pool: maybe *PreviewPool = null, progress: maybe VerifyProgress = null, maxWork: u64 = VerifyByteLimit)->VerificationReport fail
    {
        let request = .verificationRequest()
        return try verifyRequest(ref request, fileName, pool, progress, maxWork)
    }

    // Checks payloads in listing order so repeated names keep distinct outcomes and source ranges.
    func verifyRequest(request: *const VerificationRequest, fileName: string, pool: maybe *PreviewPool = null, progress: maybe VerifyProgress = null, maxWork: u64 = VerifyByteLimit)->VerificationReport fail
    {
        if not request.supported
        {
            fail Errors.UnsupportedFormatError{}
        }

        try checkArchiveCancellation()
        let work = VerifyScratch + request.entries.count * (#sizeof(VerificationEntry) + #sizeof(MemberVerification) + 2 * VerifyDetailLimit)
        if pool
        {
            discard try pool.reserveListingWork(work)
        }

        defer pool?.releaseListingWork(work)

        var file     = try File.open(fileName, .Open, .Read, .ReadWrite | .Delete)
        let revision = try file.version()
        try checkArchiveVersion(request.version, revision)
        var result: #returntype
        result.entries.resize(request.entries.count)
        var remaining = Math.min(maxWork, VerifyByteLimit)
        for ref recorded, index in request.entries where not recorded.isDirectory
        {
            let entry = ZipEntry{localOffset: recorded.localOffset, framing: recorded.framing, compressedSize: recorded.compressedSize,
                                 uncompressedSize: recorded.uncompressedSize, crc32: recorded.crc32,
                                 flags: recorded.flags, method: recorded.method}
            let item = ref result.entries[index]
            var failure: Swag.Error
            catch
            {
                try checkArchiveCancellation()
                try validateZipEntry(ref entry)
                let size = entry.compressedSize + entry.uncompressedSize
                if size > remaining
                {
                    item.state  = .Limit
                    item.detail = texts().ui_VerifyLimitDetail
                }
                else
                {
                    remaining  -= size
                    item.range = try verifyMember(ref file, ref entry, progress)
                    item.state = .Verified
                }
            } into failure

            if not failure.isEmpty()
            {
                let error = failure.value()
                if error is File.SnapshotCopyCancelledError
                {
                    try failure.raise()
                }

                item.detail = verificationDetail(error)
                if error is Errors.UnsupportedFormatError
                {
                    item.state = .Unsupported
                }
                else if error is Errors.InvalidFormatError
                {
                    item.state = .Damaged
                }
                else
                {
                    item.state = .Unreadable
                }
            }

            if item.state == .Verified
            {
                result.verified += 1
            }
            else
            {
                result.other += 1
            }
        }

        try checkArchiveCancellation()
        try checkArchiveVersion(revision, try file.version())
        return result
    }
}

private impl Zip
{
    func verifyMember(file: *File.FileStream, entry: *const ZipEntry, progress: maybe VerifyProgress)->MemberRange fail
    {
        let offset = try zipPayloadOffset(file, entry)
        var output = VerifyOutput{progress: progress}
        if entry.method == 0
        {
            if entry.compressedSize != entry.uncompressedSize
            {
                fail Errors.InvalidFormatError{texts().err_SizeMismatch}
            }

            var input = VerifyInput{file: file, offset: offset, remaining: entry.compressedSize}
            var buffer: Array!{u8}
            buffer.resize(Math.min(VerifyChunk, entry.compressedSize))
            while input.remaining
            {
                let count = try input.read(buffer.toSlice())
                try output.write(buffer.toSlice()[until count])
            }
        }
        else
        {
            let write = func|output = ref output|(bytes: [..] const u8) fail { try output.write(bytes) }
            try decodeZipDeflate(file, entry, offset, write)
        }

        if output.count != entry.uncompressedSize
        {
            fail Errors.InvalidFormatError{texts().err_SizeMismatch}
        }

        if output.crc.value() != entry.crc32
        {
            fail Errors.InvalidFormatError{texts().err_Checksum}
        }

        return {offset: offset, length: entry.compressedSize, known: true}
    }
}

impl Zip
{
    // The compressed member length ends at the final Deflate block, before any descriptor.
    func decodeZipDeflate(file: *File.FileStream, entry: *const ZipEntry, offset: u64, write: Compress.InflateWrite) fail
    {
        var input    = VerifyInput{file: file, offset: offset, remaining: entry.compressedSize}
        let read     = func|input = ref input|(bytes: [..] u8)->u64 fail { return try input.read(bytes) }
        var failure: Swag.Error
        let consumed = catch Compress.Inflate.decompressStream(read, write, entry.uncompressedSize) into failure orelse 0
        if failure.value() is Errors.UnsupportedFormatError
        {
            fail Errors.InvalidFormatError{texts().err_SizeMismatch}
        }

        try failure.raise()
        if consumed != entry.compressedSize
        {
            fail Errors.InvalidFormatError{texts().err_VerifyPackedSize}
        }
    }
}

private struct VerifyInput
{
    late file: *File.FileStream
    offset:    u64
    remaining: u64
}

private impl VerifyInput
{
    mtd read(output: [..] u8)->u64 fail
    {
        try checkVerificationCancellation()
        let count = Math.min(.remaining, output.count)
        if count and not (try .file.readExactAt(.offset, output[until count]))
        {
            fail Errors.InvalidFormatError{texts().err_PayloadTruncated}
        }

        .offset    += count
        .remaining -= count
        return count
    }
}

private struct VerifyOutput
{
    crc:      Hash.Crc32
    count:    u64
    progress: maybe VerifyProgress
}

private impl VerifyOutput
{
    mtd write(bytes: [..] const u8) fail
    {
        try checkVerificationCancellation()
        .crc.update(bytes)
        .count += bytes.count
        if .progress and not .progress(.count)
        {
            fail File.SnapshotCopyCancelledError{}
        }
    }
}

private func checkVerificationCancellation() fail
{
    if Swag.isCancelled()
    {
        fail File.SnapshotCopyCancelledError{}
    }
}

// Keep failure text for every entry within the report's work reservation.
private func verificationDetail(error: maybe any)->String
{
    let message = Viewer.failureText(error)
    if message.count <= VerifyDetailLimit
    {
        return message
    }

    let bytes = message.toSlice()
    var end   = VerifyDetailLimit
    while end and (bytes[end] & 0xC0) == 0x80
    {
        end -= 1
    }

    return String.from(message.toString()[until end])
}
