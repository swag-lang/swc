#global internal
#global namespace Viewers.Archive

using Core, Swagscope.Viewers.Binary

// An encoded payload's half-open range in its immediate archive file.
struct MemberRange
{
    offset: u64
    length: u64
    known:  bool
}

// Link records expose a target as metadata and never supply a file payload to a viewer.
enum LinkKind
{
    None
    Hard
    Symbolic
}

// Directory evidence needed when opening or testing one ZIP member.
struct ZipFraming
{
    directoryOffset: u64
    nameDigest:      Hash.Sha256.Digest
    sizes64:         bool
}

// The reader a member goes back to when its bytes are asked for.
enum MemberContainer: u8
{
    None     // A ZIP, TAR, compressed stream or Debian member.
    SevenZip
    Rar
    Cab
    Iso     // ISO 9660, with or without Rock Ridge names.
    Cpio
    Document     // Taken out of a document that is not an archive.
}

// One browsable member of an archive.
struct ZipEntry
{
    path:             String
    compressedSize:   u64     // Packed bytes when memberHasPackedSize reports true.
    uncompressedSize: u64     // Decoded member bytes, or a bound for a converted member.
    localOffset:      u64     // ZIP local header position in the immediate archive.
    framing:          ZipFraming
    dataOffset:       u64     // Payload position in the decoded TAR stream for TAR entries.
    crc32:            u32     // Recorded checksum for ZIP and single-member standalone GZIP.
    method:           u16     // ZIP codec number. TAR and compressed streams use the format flags below.
    flags:            u16
    unixMode:         u16     // POSIX mode recorded by the archive, including type bits when supplied.
    unixModeKnown:    bool
    isDirectory:      bool
    linkKind:         LinkKind
    tarLinkTarget:    String              // Target already read from the validated TAR header or PAX record.
    isTar:            bool                // Payload is a TAR member addressed by its decoded dataOffset.
    isGzip:           bool                // Payload must first be decoded from a GZIP stream.
    gzipMembers:      u64                 // Number of GZIP members in a standalone stream.
    isZstdTar:        bool                // Payload belongs to a Zstandard-compressed TAR stream.
    isDebian:         bool                // Stored member of a read-only Debian package.
    codec:            u8                  // Whole-stream codec of a non-GZIP compressed file: 0 Zstandard, 1 bzip2, 2 xz.
    container:        MemberContainer     // Reader of a member that is neither ZIP nor TAR.
    rarWindowBits:    u8                  // Dictionary exponent for independently compressed RAR5 members.
    converted:        bool                // Written on demand from a scene, so its size is known only then.
    sourceVersion:    File.Version        // Source revision for compressed TAR, GZIP and Debian member offsets.
    modified:         Time.DateTime       // Recorded modification as local wall time; zero if unavailable.
}

impl ZipEntry
{
    mtd const isLink()->bool => .linkKind != .None
    mtd const isCompressedTar()->bool => .isTar and (.isGzip or .isZstdTar)

    // The directory record of a ZIP member, without the name that the listing already decoded.
    mtd const zipRecord()->Compress.Zip.Entry
    {
        var result: #returntype
        with result
        {
            .nameDigest       = me.framing.nameDigest
            result.compressedSize   = me.compressedSize
            result.uncompressedSize = me.uncompressedSize
            result.localOffset      = me.localOffset
            result.crc32            = me.crc32
            result.flags            = me.flags
            result.method           = me.method
            .sizes64          = me.framing.sizes64
            .directoryOffset  = me.framing.directoryOffset
        }

        return result
    }
}

// Archive members sorted by path, ignoring case.
struct Zip
{
    entries:          Array!{ZipEntry}
    sourceVersion:    File.Version
    contents:         ContentsKind     // The document these members were taken out of, or `None` for an archive.
    compressedSize:   u64     // Sum over the file entries; directories do not count
    uncompressedSize: u64     // Sum over the file entries; directories do not count
    comment:          String
    debianVersion:    String     // Version found in a Debian package marker.
    hasZipDirectory:  bool
}

private func sameAsciiName(left, right: string)->bool
{
    if left.count != right.count
    {
        return false
    }

    for value, index in left
    {
        let other = right[index]
        if value != other and (value >= 128 or other >= 128 or Latin1.toLower(value) != Latin1.toLower(other))
        {
            return false
        }
    }

    return true
}

impl Zip
{
    mtd const isDebian()->bool => not .debianVersion.isEmpty()

    // Restores the order that [[Zip.tryFindEntry]] searches.
    mtd sortEntries()
    {
        .entries.sort(func(a, b) => Text.compareNames(a.path.toSlice(), b.path.toSlice(), {natural: false}))
    }

    // Returns the first entry stored at `path`, or null when the archive has none.
    //
    // Readers of packaged documents look up many parts, so the search halves the entries in their
    // sorted order, which ignores case, down to the paths equal to `path` but for case. The first
    // of them stored with exactly its case is the one a scan in that order would find.
    // OPC readers may also accept a unique ASCII case variant when there is no exact match.
    mtd const tryFindEntry(path: string, acceptCaseVariant = false)->maybe *const ZipEntry
    {
        var first = 0_u64
        var last  = .entries.count
        while first < last
        {
            let middle = first + (last - first) / 2
            if Text.compareNames(.entries[middle].path.toSlice(), path, {natural: false}) < 0
            {
                first = middle + 1
            }
            else
            {
                last = middle
            }
        }

        var alternative: maybe *const ZipEntry
        var ambiguous = false
        for index in first until .entries.count
        {
            let entry = ref .entries[index]
            if Text.compareNames(entry.path.toSlice(), path, {natural: false}) != 0
            {
                break
            }

            if entry.path == path
            {
                return entry
            }

            if acceptCaseVariant and sameAsciiName(entry.path, path)
            {
                ambiguous   = ambiguous or alternative != null
                alternative = entry
            }
        }

        return ambiguous ? null : alternative
    }

    // Reads a ZIP central directory, TAR entries, or a bounded GZIP stream.
    // TAR entries also support bounded whole-stream GZIP and Zstandard compression.
    //
    // The end record must close the file exactly. Multi-disk archives and directories beyond the
    // entry and size limits fail before any entry is decoded.
    func load(fileName: string)->Zip fail => try loadForPreview(fileName, null)

    // Reuses a decoded TAR when its open source revision is already in the window pool.
    func loadForPreview(fileName: string, pool: maybe *PreviewPool)->Zip fail
    {
        if sameAsciiName(Path.extension(fileName) orelse "", ".deb")
        {
            return try loadDebianPackage(fileName)
        }

        var result: #returntype
        var file     = try File.MappedFile.open(fileName)
        let version  = catch file.version() orelse {}
        let fileSize = try file.size()
        result.sourceVersion = version

        if fileSize >= 2
        {
            let first = try file.map(0, Math.min(fileSize, 4_u64))
            let bytes = first.bytes()
            if bytes[0] == 0x1F and bytes[1] == 0x8B
            {
                return try loadGzip(fileName, pool)
            }

            if bytes.count == 4
            {
                let magic = try readU32(bytes, 0)
                if magic == 0xFD2FB528 or (magic & 0xFFFFFFF0) == 0x184D2A50
                {
                    return try loadZstdTar(fileName, pool)
                }
            }

            if streamCodec(bytes) != 0 or
               (bytes.count == 4 and
                bytes[0] == 0xFD and
                bytes[1] == 0x37 and
                bytes[2] == 0x7A and
                bytes[3] == 0x58)
            {
                return try loadZstdTar(fileName, pool)
            }

            if fileSize >= 32
            {
                let foreign = try loadForeign(fileName, file, fileSize, version)
                if foreign.entries.count
                {
                    return foreign
                }
            }
        }

        // TAR has no end directory. Its first header begins at byte zero; it shares the same
        // entry model so Explorer, previews, and nested browsing use the regular archive path.
        if fileSize >= Compress.Tar.BlockSize
        {
            let first = try file.map(0, Compress.Tar.BlockSize)
            if Compress.Tar.isHeader(first.bytes(), fileSize)
            {
                var tar = try loadTar(ref file, fileSize)
                try checkArchiveVersion(version, catch file.version() orelse {})
                tar.sourceVersion = version
                return tar
            }
        }

        if fileSize < 22
        {
            fail Errors.InvalidFormatError{texts().err_TooShort}
        }

        var failure: Swag.Error
        catch
        {
            try readZipDirectory(ref file, fileSize, ref result)
        } into failure

        try raiseContainerFailure(ref failure)
        result.sortEntries()
        try checkArchiveVersion(version, catch file.version() orelse {})
        result.hasZipDirectory = true
        return result
    }

    // Returns a regular member's bytes after checking its declared size, compression and CRC.
    func loadEntry(archiveFileName: string,
                   entry: *const ZipEntry,
                   sourceRange: maybe *MemberRange = null,
                   expectedVersion: File.Version = {})->Array!{u8} fail
    {
        if entry.isDirectory
        {
            fail Errors.BadParameterError{texts().err_DirectoryContent}
        }

        if entry.isLink()
        {
            fail Errors.UnsupportedFormatError{texts().err_LinkContent}
        }

        return try loadEntryBytes(archiveFileName, entry, sourceRange, expectedVersion)
    }

    // Returns a recorded link target independently of the existence or location of its name.
    // TAR has already validated and copied the header metadata. Only ZIP has target bytes in
    // a separate stored or compressed payload, with its own integrity check and source range.
    func loadLinkTarget(archiveFileName: string,
                        entry: *const ZipEntry,
                        sourceRange: maybe *MemberRange = null,
                        expectedVersion: File.Version = {})->String fail
    {
        Swag.assert(entry.isLink())
        if entry.isTar or entry.container == .Iso or entry.container == .Cpio
        {
            if sourceRange
            {
                deref sourceRange = {}
            }

            return entry.tarLinkTarget
        }

        if entry.uncompressedSize > LinkTargetLimit or entry.compressedSize > 2 * LinkTargetLimit
        {
            fail Errors.UnsupportedFormatError{texts().err_EntryTooLarge}
        }

        let bytes = try loadEntryBytes(archiveFileName, entry, sourceRange, expectedVersion)
        return Compress.Zip.decodeText(bytes.toSlice(), utf8: true)
    }

    // Returns the first `limit` bytes of a regular ZIP member, or all of a shorter one, and expands no more than that.
    //
    // A checksum covers a whole member, so nothing vouches for the bytes of a longer one. Callers show them for the time
    // it takes to load the member, and trust only the latter.
    func loadEntryStart(archiveFileName: string, entry: *const ZipEntry, limit: u64)->Array!{u8} fail
    {
        if entry.uncompressedSize <= limit
        {
            return try loadEntry(archiveFileName, entry)
        }

        if entry.isDirectory or
           entry.isLink() or
           entry.isTar or
           entry.isGzip or
           entry.isZstdTar or
           entry.isDebian or
           entry.container != .None
        {
            fail Errors.UnsupportedFormatError{texts().err_EntryTooLarge}
        }

        try validateZipEntry(entry)
        var stream    = try File.openReadLive(archiveFileName)
        var offset    = try zipPayloadOffset(ref stream, entry)
        var remaining = entry.compressedSize
        let read      = func|stream = ref stream, offset = ref offset, remaining = ref remaining|(bytes: [..] u8)->u64 fail
        {
            try Zip.checkArchiveCancellation()
            let count = Math.min(bytes.count, deref remaining)
            if count and not (try stream.readExactAt(deref offset, bytes[until count]))
            {
                fail Errors.InvalidFormatError{texts().err_PayloadTruncated}
            }

            deref offset    += count
            deref remaining -= count
            return count
        }

        var result: #returntype
        result.reserve(limit)
        if entry.method == 0
        {
            result.resize(limit)
            result.resize(try read(result.toSlice()))
        }
        else
        {
            // Failing the callback is the way to stop the decoder once the start is complete.
            let write = func|result = ref result, limit|(bytes: [..] const u8) fail
            {
                result.add(bytes[until Math.min(bytes.count, limit - result.count)])
                if result.count == limit
                {
                    fail File.SnapshotCopyCancelledError{}
                }
            }

            var stopped: Swag.Error
            discard catch Compress.Inflate.decompressStream(read, write) into stopped
            if result.count < limit
            {
                try stopped.raise()
            }
        }

        if result.count != limit
        {
            fail Errors.InvalidFormatError{texts().err_SizeMismatch}
        }

        return result
    }

    private func loadEntryBytes(archiveFileName: string,
                                entry: *const ZipEntry,
                                sourceRange: maybe *MemberRange,
                                expectedVersion: File.Version = {})->Array!{u8} fail
    {
        if entry.isDebian
        {
            if entry.uncompressedSize > previewLimit()
            {
                fail Errors.UnsupportedFormatError{texts().err_DebianPreviewTooLarge}
            }

            return try loadDebianMember(archiveFileName, entry, sourceRange, expectedVersion)
        }

        if entry.container == .Document
        {
            return try loadContentsMember(archiveFileName, entry, expectedVersion)
        }

        if entry.container != .None
        {
            return try loadForeignMember(archiveFileName, entry, sourceRange, expectedVersion)
        }

        if entry.isZstdTar
        {
            var file    = try File.open(archiveFileName, .Open, .Read, .ReadWrite | .Delete)
            let version = try file.version()
            try checkArchiveVersion(entry.sourceVersion, version)
            try checkArchiveVersion(expectedVersion, version)
            var decoded = try decodeZstdTarFile(ref file, version)
            if not entry.isTar
            {
                if decoded.count != entry.uncompressedSize
                {
                    fail Errors.InvalidFormatError{texts().err_SizeMismatch}
                }

                if sourceRange
                {
                    deref sourceRange = {offset: 0, length: entry.compressedSize, known: true}
                }

                return #move decoded
            }

            return try loadDecodedTarEntry(decoded.toSlice(), entry, sourceRange)
        }

        if entry.isGzip
        {
            var file    = try File.open(archiveFileName, .Open, .Read, .ReadWrite | .Delete)
            let version = catch file.version() orelse {}
            if entry.isTar or entry.gzipMembers > 1
            {
                try checkGzipVersion(entry.sourceVersion, version)
            }

            try checkArchiveVersion(expectedVersion, version)
            let decoded = try decodeGzipFile(ref file, version)
            if entry.isTar
            {
                return try loadDecodedTarEntry(decoded.bytes.toSlice(), entry, sourceRange)
            }

            if decoded.bytes.count != entry.uncompressedSize
            {
                fail Errors.InvalidFormatError{texts().err_GzipSize}
            }

            if decoded.crc32 != entry.crc32 or
               decoded.packedSize != entry.compressedSize or
               decoded.members != entry.gzipMembers
            {
                fail Errors.InvalidFormatError{texts().err_GzipEntryChanged}
            }

            if sourceRange
            {
                deref sourceRange = decoded.sourceRange
            }

            return #move decoded.bytes
        }

        let checkVersion = expectedVersion.sameFile(expectedVersion)
        if entry.isTar
        {
            if entry.uncompressedSize > previewLimit()
            {
                fail Errors.UnsupportedFormatError{texts().err_EntryTooLarge}
            }

            var file = try File.MappedFile.open(archiveFileName)
            if checkVersion
            {
                try checkArchiveVersion(expectedVersion, catch file.version() orelse {})
            }

            let length = try file.size()
            if entry.dataOffset > length or entry.uncompressedSize > length - entry.dataOffset
            {
                fail Errors.InvalidFormatError{texts().err_TarPayloadOutside}
            }

            let region = try file.map(entry.dataOffset, entry.uncompressedSize)
            var result: #returntype
            result.add(region.bytes())
            if checkVersion
            {
                try checkArchiveVersion(expectedVersion, catch file.version() orelse {})
            }

            if sourceRange
            {
                deref sourceRange = {offset: entry.dataOffset, length: entry.uncompressedSize, known: true}
            }

            return result
        }

        try validateZipEntry(entry)

        var stream: File.FileStream
        if checkVersion
        {
            stream = #move try File.open(archiveFileName, .Open, .Read, .ReadWrite | .Delete)
            try checkArchiveVersion(expectedVersion, catch stream.version() orelse {})
        }
        else
        {
            stream = #move try File.openReadLive(archiveFileName)
        }

        let dataOffset = try zipPayloadOffset(ref stream, entry)
        let record     = entry.zipRecord()
        var failure: Swag.Error
        var plain      = catch Compress.Zip.unpack(archiveReader(ref stream), ref record, dataOffset) into failure orelse {}
        try raiseContainerFailure(ref failure)
        if checkVersion
        {
            try checkArchiveVersion(expectedVersion, catch stream.version() orelse {})
        }

        if sourceRange
        {
            deref sourceRange = {offset: dataOffset, length: entry.compressedSize, known: true}
        }

        return plain
    }

    func validateZipEntry(entry: *const ZipEntry) fail
    {
        if entry.flags & Compress.Zip.FlagEncrypted
        {
            fail Errors.UnsupportedFormatError{texts().err_Encrypted}
        }

        if entry.uncompressedSize > previewLimit()
        {
            fail Errors.UnsupportedFormatError{texts().err_EntryTooLarge}
        }

        if entry.compressedSize > previewLimit()
        {
            fail Errors.UnsupportedFormatError{texts().err_PackedTooLarge}
        }

        if entry.method != 0 and entry.method != 8
        {
            fail Errors.UnsupportedFormatError{Errors.mkString(Format.toString(texts().err_Method, entry.method))}
        }
    }

    // Reconciles the local record with the listed entry before exposing its encoded byte range.
    func zipPayloadOffset(stream: *File.FileStream, entry: *const ZipEntry)->u64 fail
    {
        let record = entry.zipRecord()
        let size   = try stream.size()
        var failure: Swag.Error
        let result = catch Compress.Zip.payloadOffset(archiveReader(stream), size, ref record) into failure orelse 0
        try raiseContainerFailure(ref failure)
        return result
    }

    private func loadDecodedTarEntry(decoded: [..] const u8, entry: *const ZipEntry, sourceRange: maybe *MemberRange)->Array!{u8} fail
    {
        if entry.dataOffset > decoded.count or entry.uncompressedSize > decoded.count - entry.dataOffset
        {
            fail Errors.InvalidFormatError{texts().err_TarPayloadOutside}
        }

        var result: #returntype
        result.add(decoded[entry.dataOffset until entry.dataOffset + entry.uncompressedSize])
        if sourceRange
        {
            // The outer stream compresses all of the TAR bytes together.
            deref sourceRange = {}
        }

        return result
    }

    private func reserveEntry(archiveFileName: string, entry: *const ZipEntry, key: string, pool: maybe *PreviewPool, expectedVersion: File.Version, cachedBytes: *Array!{u8})->bool fail
    {
        if entry.isDebian
        {
            fail Errors.UnsupportedFormatError{texts().err_DebianReadOnly}
        }

        if entry.isLink()
        {
            fail Errors.UnsupportedFormatError{texts().err_LinkContent}
        }

        if entry.isDirectory
        {
            fail Errors.BadParameterError{texts().err_DirectoryContent}
        }

        try checkArchiveCancellation()
        var cached = false
        if pool
        {
            if entry.isCompressedTar()
            {
                let source  = try File.open(archiveFileName, .Open, .Read, .ReadWrite | .Delete)
                let version = catch source.version() orelse {}
                if version.sameFile(version)
                {
                    if entry.isGzip
                    {
                        try checkGzipVersion(entry.sourceVersion, version)
                    }
                    else
                    {
                        try checkArchiveVersion(entry.sourceVersion, version)
                    }

                    try checkArchiveVersion(expectedVersion, version)
                    cached = try pool.reserveTarMember(key, version, entry, cachedBytes)
                }
            }

            if not cached
            {
                let memberWork = Math.min(entry.compressedSize, previewLimit()) + Math.min(entry.uncompressedSize, previewLimit())
                let work       = entry.isZstdTar ? zstdTarWorkLimit() : (entry.isGzip ? gzipWorkLimit() : memberWork)
                try pool.reserve(key, entry.uncompressedSize, work)
            }
        }

        return cached
    }

    // Publishes a validated member as a read-only file in memory. The pool owns its name.
    func openEntry(archiveFileName: string, entry: *const ZipEntry, fileName: string, pool: *PreviewPool, sourceRange: maybe *MemberRange = null, expectedVersion: File.Version = {})->String fail
    {
        let key    = Guid128.random().toString()
        var plain: Array!{u8}
        let cached = try reserveEntry(archiveFileName, entry, key, pool, expectedVersion, ref plain)
        defer pool.finish(key, written: false, needsCleanup: false)
        if not cached
        {
            plain = try loadEntryBytes(archiveFileName, entry, sourceRange, expectedVersion)
        }

        try checkArchiveCancellation()
        let size = plain.count
        var file = try File.MemoryFile.create(fileName, #move plain)
        return try pool.publishMemory(key, #move file, size)
    }

    // Writes one validated archive entry to an explicit destination.
    func extractEntry(archiveFileName: string,
                      entry: *const ZipEntry,
                      destination: string,
                      sourceRange: maybe *MemberRange = null,
                      pool: maybe *PreviewPool = null,
                      expectedVersion: File.Version = {}) fail
        where ends pool
    {
        var plain: Array!{u8}
        let cached          = try reserveEntry(archiveFileName, entry, destination, pool, expectedVersion, ref plain)
        var ownsDestination = false
        var written         = false
        defer
        {
            if pool
            {
                pool.finish(destination, written, needsCleanup: ownsDestination and not written)
            }
            else if ownsDestination and not written
            {
                discard catch File.delete(destination)
            }
        }

        var checkedRange: MemberRange
        if not cached
        {
            plain = #move try loadEntryBytes(archiveFileName, entry, ref checkedRange, expectedVersion)
        }

        try checkArchiveCancellation()
        var output = try File.open(destination, .CreateNew, .Write, .Delete)
        ownsDestination = true
        var at = 0_u64
        while at < plain.count
        {
            let end = Math.min(plain.count, at + ArchiveCopyChunk)
            try checkArchiveCancellation()
            try output.writeAll(plain[at until end])
            at = end
        }

        try checkArchiveCancellation()
        output.close()
        written = true
        if sourceRange
        {
            deref sourceRange = checkedRange
        }
    }
}

// The fixed values of the ZIP format, and the readers the loader is built from.
private impl Zip
{
    const GzipHeaderLimit = 1024 * 1024_u64

    // The expanding byte array can double in capacity and Inflate can reserve SIMD padding.
    internal func previewLimit()->u64 => Hardware.memoryShare(256 * 1024 * 1024_u64)
    internal func gzipWorkLimit()->u64 => previewLimit() + 2 * (previewLimit() + #sizeof(Math.Simd.U8x16))
    func zstdTarInputLimit()->u64 => Hardware.memoryShare(64 * 1024 * 1024_u64)
    func zstdTarOutputLimit()->u64 => Hardware.memoryShare(128 * 1024 * 1024_u64)

    // Covers decoded capacity growth, the member copy and Core's buffered frame batches.
    internal func zstdTarWorkLimit()->u64 => zstdTarInputLimit() + 3 * zstdTarOutputLimit() + Hardware.memoryShare(16 * 1024 * 1024_u64)
    const ArchiveCopyChunk = 1024 * 1024_u64

    struct GzipDocument
    {
        fileSize:    u64
        packedSize:  u64
        members:     u64
        bytes:       Array!{u8}
        name:        String
        sourceRange: MemberRange
        crc32:       u32
    }

    // Bounds that keep a hostile directory or entry from exhausting memory: the directory is read
    // whole, and an entry is inflated whole to be previewed.
    const EntryLimit            = 250_000_u64
    func directoryLimit()->u64 => Hardware.memoryShare(512 * 1024 * 1024_u64)
    const LinkTargetLimit       = 32 * 1024_u64

    // Creator systems with POSIX mode bits in the high word of external attributes.
    const CreatorUnix      = 3_u8
    const CreatorMacOs     = 19_u8
    const UnixTypeMask     = 0xF000_u32
    const UnixSymbolicLink = 0xA000_u32

    // General-purpose flags of an entry.
    const FlagEncrypted  = 1_u16
    const FlagDescriptor = 1_u16 << 3
    const FlagUtf8       = 1_u16 << 11

    // A standalone stream exposes its concatenated content. TAR offsets use that same stream.
    func decodeGzip(bytes: [..] const u8)->GzipDocument fail
    {
        if not bytes.count
        {
            fail Errors.InvalidFormatError{texts().err_GzipHeader}
        }

        var gzip:   Compress.Gzip
        var result: #returntype
        var offset: u64
        while offset < bytes.count
        {
            try checkArchiveCancellation()
            let encoded   = bytes[offset to]
            let remaining = previewLimit() - result.bytes.count
            var failure: Swag.Error
            let member    = catch gzip.decompressMember(ref result.bytes, encoded, remaining, GzipHeaderLimit) into failure orelse {}
            if not failure.isEmpty()
            {
                let error = failure.value()
                if error is Errors.UnsupportedFormatError
                {
                    fail Errors.UnsupportedFormatError{texts().err_GzipTooLarge}
                }

                fail Errors.InvalidFormatError{Errors.mkString(Format.toString(texts().err_GzipMember, result.members + 1, Errors.message(error)))}
            }

            if not offset
            {
                result.name = Compress.Zip.decodeText(encoded[member.nameOffset until member.nameOffset + member.nameSize], false)
                if member.encodedSize == bytes.count
                {
                    result.sourceRange = {offset: member.compressedOffset, length: member.compressedSize, known: true}
                    result.crc32       = member.crc32
                }
            }

            result.members    += 1
            result.packedSize += member.compressedSize
            offset            += member.encodedSize
        }

        try checkArchiveCancellation()
        result.fileSize = bytes.count
        return result
    }

    internal func checkArchiveCancellation() fail
    {
        if Swag.isCancelled()
        {
            fail File.SnapshotCopyCancelledError{}
        }
    }

    func checkGzipVersion(expected, current: File.Version) fail
    {
        if expected.sameFile(expected) and not expected.sameVersion(current)
        {
            fail Errors.InvalidFormatError{texts().err_GzipEntryChanged}
        }
    }

    internal func checkArchiveVersion(expected, current: File.Version) fail
    {
        if expected.sameFile(expected) and not expected.sameVersion(current)
        {
            fail Errors.InvalidFormatError{texts().err_ArchiveChanged}
        }
    }

    // Reads a bounded compressed stream from the same open revision used for its member offsets.
    func readCompressedFile(file: *File.FileStream, version: File.Version, limit: u64, tooLarge, changed: string)->Array!{u8} fail
    {
        let size = try file.size()
        if size > limit
        {
            fail Errors.UnsupportedFormatError{tooLarge}
        }

        try checkArchiveCancellation()
        var packed: Array!{u8}
        packed.resize(size)
        var at = 0_u64
        while at < packed.count
        {
            let end = Math.min(packed.count, at + ArchiveCopyChunk)
            try checkArchiveCancellation()
            if not try file.readExact(packed[at until end])
            {
                fail Errors.InvalidFormatError{changed}
            }

            at = end
        }

        let after = catch file.version() orelse {}
        if version.sameFile(version) and not version.sameVersion(after)
        {
            fail Errors.InvalidFormatError{changed}
        }

        return packed
    }

    func decodeGzipFile(file: *File.FileStream, version: File.Version)->GzipDocument fail
    {
        let packed = try readCompressedFile(file, version, previewLimit(), texts().err_GzipTooLarge, texts().err_GzipEntryChanged)
        return try decodeGzip(packed.toSlice())
    }

    func decodeZstdTarFile(file: *File.FileStream, version: File.Version)->Array!{u8} fail
    {
        let packed = try readCompressedFile(file, version, zstdTarInputLimit(), texts().err_ZstdTarTooLarge, texts().err_ArchiveChanged)
        try checkArchiveCancellation()
        var decoded: Array!{u8}
        switch streamCodec(packed.toSlice())
        {
        case 1:  decoded = #move try Compress.Bzip2.decompress(packed.toSlice(), zstdTarOutputLimit())
        case 2:  decoded = #move try Compress.Xz.decompress(packed.toSlice(), zstdTarOutputLimit())
        default: decoded = #move try Compress.Zstd.decompress(packed.toSlice(), zstdTarOutputLimit())
        }

        try checkArchiveCancellation()
        return decoded
    }

    func indexCompressedTar(decoded: *Array!{u8}, size: u64, version: File.Version, zstd: bool, pool: maybe *PreviewPool, generation: u64, codec: u8 = 0)->Zip fail
    {
        var result = try loadTarBytes(decoded.toSlice())
        for ref entry in result.entries
        {
            entry.isGzip        = not zstd
            entry.isZstdTar     = zstd
            entry.codec         = codec
            entry.sourceVersion = version
        }

        result.compressedSize = size
        result.sourceVersion  = version
        try checkArchiveCancellation()
        pool?.storeTar(generation, version, decoded, ref result)
        return result
    }

    func loadZstdTar(fileName: string, pool: maybe *PreviewPool)->Zip fail
    {
        try checkArchiveCancellation()
        var file    = try File.open(fileName, .Open, .Read, .ReadWrite | .Delete)
        let version = try file.version()
        if pool
        {
            var cached: Zip
            if pool.loadTarListing(version, ref cached)
            {
                try checkArchiveCancellation()
                return cached
            }
        }

        let work = zstdTarWorkLimit()
        let generation = pool ? try pool.reserveListingWork(work) : 0_u64
        defer pool?.releaseListingWork(work)
        let size    = try file.size()
        var decoded = try decodeZstdTarFile(ref file, version)
        let codec   = try streamCodecOfFile(fileName)
        if not Compress.Tar.isHeader(decoded.toSlice(), decoded.count)
        {
            // A bare Zstandard, bzip2 or xz file exposes its one decoded payload.
            var path = Path.fileName(fileName) orelse "content"
            for suffix in [".bz2", ".xz", ".zst", ".BZ2", ".XZ", ".ZST"]
            {
                if Utf8.endsWith(path, suffix)
                {
                    path = path[0 until path.count - suffix.count]
                }
            }

            var entry: ZipEntry
            entry.path             = String.from(path.count == 0 ? "content" : path)
            entry.compressedSize   = size
            entry.uncompressedSize = decoded.count
            entry.isZstdTar        = true
            entry.codec            = codec
            entry.sourceVersion    = version
            var single: Zip
            single.compressedSize   = size
            single.uncompressedSize = decoded.count
            single.sourceVersion    = version
            single.entries.add(#move entry)
            return single
        }

        return try indexCompressedTar(ref decoded, size, version, true, pool, generation, codec)
    }

    // 0 Zstandard, 1 bzip2, 2 xz, recognised from the stream signature.
    func streamCodec(packed: [..] const u8)->u8
    {
        if packed.count >= 3 and packed[0] == 0x42 and packed[1] == 0x5A and packed[2] == 0x68
        {
            return 1
        }

        if packed.count >= 6 and
           packed[0] == 0xFD and
           packed[1] == 0x37 and
           packed[2] == 0x7A and
           packed[3] == 0x58 and
           packed[4] == 0x5A and
           packed[5] == 0
        {
            return 2
        }

        return 0
    }

    func streamCodecOfFile(fileName: string)->u8 fail
    {
        var file = try File.MappedFile.open(fileName)
        let size = try file.size()
        if size < 6
        {
            return 0
        }

        let first = try file.map(0, 6)
        return streamCodec(first.bytes())
    }

    // Exposes a single compressed file or the members of a TAR.GZ through the archive model.
    func loadGzip(fileName: string, pool: maybe *PreviewPool)->Zip fail
    {
        try checkArchiveCancellation()
        var file    = try File.open(fileName, .Open, .Read, .ReadWrite | .Delete)
        let version = catch file.version() orelse {}
        if pool
        {
            var cached: Zip
            if pool.loadTarListing(version, ref cached)
            {
                try checkArchiveCancellation()
                return cached
            }
        }

        let work = gzipWorkLimit()
        let generation = pool ? try pool.reserveListingWork(work) : 0_u64
        defer pool?.releaseListingWork(work)
        var decoded = try decodeGzipFile(ref file, version)
        if Compress.Tar.isHeader(decoded.bytes.toSlice(), decoded.bytes.count)
        {
            return try indexCompressedTar(ref decoded.bytes, decoded.fileSize, version, false, pool, generation)
        }

        var path = decoded.name
        if path.isEmpty()
        {
            path = Path.fileName(fileName) orelse "content.gz"
            if Utf8.endsWith(path.toSlice(), ".gz")
            {
                path = path.toString()[0 until path.count - 3]
            }
        }

        path = cleanPath(path.toString())
        if path.isEmpty()
        {
            path = "content"
        }

        var entry: ZipEntry
        entry.path             = #move path
        entry.compressedSize   = decoded.packedSize
        entry.uncompressedSize = decoded.bytes.count
        entry.crc32            = decoded.crc32
        entry.isGzip           = true
        entry.gzipMembers      = decoded.members
        entry.sourceVersion    = version
        var result: #returntype
        result.compressedSize   = decoded.fileSize
        result.uncompressedSize = decoded.bytes.count
        result.sourceVersion    = version
        result.entries.add(#move entry)
        return result
    }

    // Parses a bounded TAR archive, keeping file payloads as source offsets until preview.
    func loadTar(file: *File.MappedFile, fileSize: u64)->Zip fail
    {
        let mapped = try file.map(0, fileSize)
        return try loadTarBytes(mapped.bytes())
    }

    // Parses a bounded TAR archive from either a mapped file or a decoded stream.
    func loadTarBytes(bytes: [..] const u8)->Zip fail
    {
        var result:  #returntype
        var reader     = Compress.Tar.Reader.create(bytes)
        var record:  Compress.Tar.Entry
        var entryCount = 0_u64
        var linkBytes  = 0_u64
        var failure: Swag.Error
        catch
        {
            for
            {
                try checkArchiveCancellation()
                if not try reader.next(ref record)
                {
                    break
                }

                let path = cleanPath(record.path)
                if path.isEmpty()
                {
                    continue
                }

                // Entries own their targets, including repeated uses of a global PAX value.
                if record.linkTarget.count > directoryLimit() - linkBytes
                {
                    fail Errors.UnsupportedFormatError{texts().err_TarLinkLimit}
                }

                linkBytes += record.linkTarget.count
                var entry: ZipEntry
                entry.path             = path
                entry.localOffset      = record.offset
                entry.dataOffset       = record.dataOffset
                entry.compressedSize   = record.size
                entry.uncompressedSize = record.size
                entry.isDirectory      = record.kind == .Directory
                entry.isTar            = true
                entry.tarLinkTarget    = #move record.linkTarget
                entry.unixMode         = record.mode
                entry.unixModeKnown    = record.hasMode
                entry.modified         = record.modified
                entry.linkKind         = record.kind == .HardLink ? LinkKind.Hard :
                                         record.kind == .SymbolicLink ? LinkKind.Symbolic : LinkKind.None

                if not entry.isDirectory
                {
                    if record.size > Swag.U64.Max - result.uncompressedSize or
                       record.size > Swag.U64.Max - result.compressedSize
                    {
                        fail Errors.InvalidFormatError{texts().err_TarNumber}
                    }

                    result.uncompressedSize += record.size
                    result.compressedSize   += record.size
                }

                result.entries.add(#move entry)
                entryCount += 1
                if entryCount > EntryLimit
                {
                    fail Errors.UnsupportedFormatError{texts().err_TooManyEntries}
                }
            }
        } into failure

        try raiseContainerFailure(ref failure)
        if not reader.isTerminated() or result.entries.isEmpty()
        {
            fail Errors.InvalidFormatError{texts().err_TarEnd}
        }

        result.entries.sort(func(a, b) => Text.compareNames(a.path.toSlice(), b.path.toSlice(), {natural: false}))
        return result
    }

    func readU16(bytes: [..] const u8, at: u64)->u16 fail
    {
        if at > bytes.count or 2 > bytes.count - at
        {
            fail Errors.InvalidFormatError{texts().err_ShortField16}
        }

        return Math.make16(bytes[at + 1], bytes[at])
    }

    func readU32(bytes: [..] const u8, at: u64)->u32 fail
    {
        if at > bytes.count or 4 > bytes.count - at
        {
            fail Errors.InvalidFormatError{texts().err_ShortField32}
        }

        return Math.make32(bytes[at + 3], bytes[at + 2], bytes[at + 1], bytes[at])
    }

    func readU64(bytes: [..] const u8, at: u64)->u64 fail
    {
        let low  = try readU32(bytes, at)
        let high = try readU32(bytes, at + 4)
        return Math.make64(high, low)
    }

    // Normalizes a stored path to single forward slashes, without a leading or trailing one.
    //
    // Control characters become U+FFFD, so a name cannot disturb the tree that shows it.
    func cleanPath(path: string)->String
    {
        var result: #returntype
        var previousSlash = false
        for value in path
        {
            let slash = value == '/' or value == '\\'
            if slash
            {
                if result.isEmpty() or previousSlash
                {
                    continue
                }

                result        += '/'_u8
                previousSlash = true
                continue
            }

            if value < 32
            {
                result += cast(rune, 0xFFFD)
            }
            else
            {
                result += value
            }

            previousSlash = false
        }

        while not result.isEmpty() and result.back() == '/'
        {
            result.removeBack()
        }

        return result
    }

    // Reads the central directory of a ZIP archive through the Core record readers.
    func readZipDirectory(file: *File.MappedFile, fileSize: u64, result: *Zip) fail
    {
        let tailSize = Math.min(fileSize, Compress.Zip.EndSearch)
        let tail     = try file.map(fileSize - tailSize, tailSize)
        let bytes    = tail.bytes()
        let read     = func|file|(offset: u64, buffer: [..] u8)->bool fail
        {
            let length = try file.size()
            if offset > length or buffer.count > length - offset
            {
                return false
            }

            let region = try file.map(offset, buffer.count)
            Memory.copy(buffer.buffer, region.bytes().buffer, buffer.count)
            return true
        }

        let directory = try Compress.Zip.findDirectory(bytes, fileSize, read)
        if directory.commentLength
        {
            let at = directory.commentOffset - (fileSize - tailSize)
            result.comment = Compress.Zip.decodeText(bytes[at until at + directory.commentLength], utf8: true)
        }

        // Validate the directory bounds before mapping its entries.
        if directory.count > EntryLimit
        {
            fail Errors.UnsupportedFormatError{texts().err_TooManyEntries}
        }

        if directory.size > directoryLimit()
        {
            fail Errors.UnsupportedFormatError{texts().err_DirectoryTooLarge}
        }

        if directory.offset > fileSize or directory.size > fileSize - directory.offset
        {
            fail Errors.InvalidFormatError{texts().err_DirectoryOutside}
        }

        let region = try file.map(directory.offset, directory.size)
        let data   = region.bytes()
        var at     = 0_u64
        for _ in directory.count
        {
            let read = try Compress.Zip.readEntry(data, at, directory.offset)
            at += read.length

            var entry = zipEntry(ref read.entry)
            if entry.path.isEmpty()
            {
                continue
            }

            if not entry.isDirectory
            {
                if entry.compressedSize > Swag.U64.Max - result.compressedSize or
                   entry.uncompressedSize > Swag.U64.Max - result.uncompressedSize
                {
                    fail Errors.InvalidFormatError{texts().err_EntrySizes}
                }

                result.compressedSize   += entry.compressedSize
                result.uncompressedSize += entry.uncompressedSize
            }

            result.entries.add(#move entry)
        }
    }

    // Lists one directory record. A name that cleans down to nothing gives an empty path.
    func zipEntry(record: *const Compress.Zip.Entry)->ZipEntry
    {
        var result: #returntype
        result.path = cleanPath(Compress.Zip.decodeText(record.name, cast(bool, record.flags & Compress.Zip.FlagUtf8)))
        if result.path.isEmpty()
        {
            return result
        }

        with result
        {
            .flags            = record.flags
            .method           = record.method
            .crc32            = record.crc32
            .compressedSize   = record.compressedSize
            .uncompressedSize = record.uncompressedSize
            .localOffset      = record.localOffset
            .modified         = record.utcModified.year ? record.utcModified.toLocal() : Compress.Zip.dosDateTime(record.dosTime, record.dosDate)
            .framing          = {record.directoryOffset, record.nameDigest, record.sizes64}
        }

        let unixMode = record.externalAttributes >> 16
        if (record.creator == CreatorUnix or record.creator == CreatorMacOs) and unixMode
        {
            result.unixMode      = cast(u16, unixMode)
            result.unixModeKnown = true
        }

        if result.unixModeKnown and (unixMode & UnixTypeMask) == UnixSymbolicLink
        {
            result.linkKind = .Symbolic
        }

        let name = record.name
        let hasDirectorySuffix = name.count and (name[name.count - 1] == '/'_u8 or name[name.count - 1] == '\\'_u8)
        result.isDirectory = not result.isLink() and (hasDirectorySuffix or cast(bool, record.externalAttributes & 0x10))
        return result
    }

    // Serves the bytes of an open archive to the Core readers, and stops them when cancelled.
    internal func archiveReader(stream: *File.FileStream)->Compress.Zip.ReadAt
    {
        return func|stream|(offset: u64, buffer: [..] u8)->bool fail
        {
            try checkArchiveCancellation()
            return try stream.readExactAt(offset, buffer)
        }
    }

    // Reports a failure of the Core container readers in the language of the viewer. Other
    // failures pass through unchanged.
    internal func raiseContainerFailure(failure: *const Swag.Error) fail
    {
        if failure.value() is Compress.Zip.ZipError as zip
        {
            let message = containerMessage(zip)
            if zip.isUnsupported()
            {
                fail Errors.UnsupportedFormatError{message}
            }

            fail Errors.InvalidFormatError{message}
        }

        if failure.value() is Compress.Tar.TarError as tar
        {
            let message = containerMessage(tar)
            if tar.isUnsupported()
            {
                fail Errors.UnsupportedFormatError{message}
            }

            fail Errors.InvalidFormatError{message}
        }

        try failure.raise()
    }

    func containerMessage(error: *const Compress.Zip.ZipError)->string
    {
        let strings = texts()
        switch error.fault
        {
        case .ShortField16:        return strings.err_ShortField16
        case .ShortField32:        return strings.err_ShortField32
        case .ExtraField:          return strings.err_ExtraField
        case .TooShort:            return strings.err_TooShort
        case .EndMissing:          return strings.err_EndMissing
        case .MultiDisk:           return strings.err_MultiDisk
        case .Zip64Locator:        return strings.err_Zip64Locator
        case .Zip64MultiDisk:      return strings.err_Zip64MultiDisk
        case .Zip64EndOutside:     return strings.err_Zip64EndOutside
        case .Zip64EndSignature:   return strings.err_Zip64EndSignature
        case .Zip64Uncompressed:   return strings.err_Zip64Uncompressed
        case .Zip64Compressed:     return strings.err_Zip64Compressed
        case .Zip64Offset:         return strings.err_Zip64Offset
        case .Zip64Disk:           return strings.err_Zip64Disk
        case .DirectoryOutside:    return strings.err_DirectoryOutside
        case .DirectoryTruncated:  return strings.err_DirectoryTruncated
        case .EntrySignature:      return strings.err_EntrySignature
        case .EntryOverflow:       return strings.err_EntryOverflow
        case .MultiDiskEntry:      return strings.err_MultiDiskEntry
        case .TooManyEntries:      return strings.err_TooManyEntries
        case .Encrypted:           return strings.err_Encrypted
        case .Method:              return unwrap Errors.mkString(Format.toString(strings.err_Method, error.method))
        case .TooLarge:            return strings.err_EntryTooLarge
        case .LocalOutside:        return strings.err_LocalOutside
        case .LocalTruncated:      return strings.err_LocalTruncated
        case .LocalSignature:      return strings.err_LocalSignature
        case .LocalMethodFlags:    return strings.err_LocalMethodFlags
        case .LocalName:           return strings.err_LocalName
        case .LocalCrc:            return strings.err_LocalCrc
        case .LocalSizes:          return strings.err_LocalSizes
        case .LocalZip64Sizes:     return strings.err_LocalZip64Sizes
        case .LocalFields:         return strings.err_LocalFields
        case .PayloadOutside:      return strings.err_PayloadOutside
        case .PayloadTruncated:    return strings.err_PayloadTruncated
        case .DescriptorTruncated: return strings.err_DescriptorTruncated
        case .DescriptorMismatch:  return strings.err_DescriptorMismatch
        case .PackedSize:          return strings.err_VerifyPackedSize
        case .SizeMismatch:        return strings.err_SizeMismatch
        case .Checksum:            return strings.err_Checksum
        }
    }

    func containerMessage(error: *const Compress.Tar.TarError)->string
    {
        let strings = texts()
        switch error.fault
        {
        case .Number:         return strings.err_TarNumber
        case .Checksum:       return strings.err_TarChecksum
        case .Path:           return strings.err_TarPath
        case .Extended:       return strings.err_TarExtended
        case .Type:           return unwrap Errors.mkString(Format.toString(strings.err_TarType, error.type))
        case .PayloadOutside: return strings.err_TarPayloadOutside
        case .LinkLimit:      return strings.err_TarLinkLimit
        case .LinkPayload:    return strings.err_TarLinkPayload
        }
    }
}
