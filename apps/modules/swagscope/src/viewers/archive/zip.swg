#global internal
#global namespace Viewers.Archive

using Core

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

    // Decodes the MS-DOS time and date of an entry; an impossible date reads as none.
    func dosDateTime(time, date: u16)->Time.DateTime
    {
        var result: #returntype
        let month = (date >> 5) & 0xF
        let day   = date & 0x1F
        if month < 1 or month > 12 or day < 1
        {
            return result
        }

        result.year   = 1980 + (date >> 9)
        result.month  = month
        result.day    = day
        result.hour   = Math.min(time >> 11, 23)
        result.minute = Math.min((time >> 5) & 0x3F, 59)
        result.second = Math.min((time & 0x1F) * 2, 59)
        return result
    }

    // Decodes a stored name or comment: as UTF-8 when `utf8` is set and the bytes are valid, as CP437 otherwise.
    func text(bytes: [..] const u8, utf8: bool)->String
    {
        if not bytes.count
        {
            return {}
        }

        if utf8 and Utf8.isValid(bytes)
        {
            return cast(string, bytes)
        }

        var result: #returntype
        result.reserve(bytes.count)
        for value in bytes
        {
            if value < 0x80
            {
                result += value
            }
            else
            {
                result += Cp437High[value - 0x80]
            }
        }

        return result
    }

    // The offset of the end record in `bytes`, the tail of the file: the last record whose comment
    // ends exactly with the file. `U64.Max` when there is none.
    func findEndRecord(bytes: [..] const u8)->u64 fail
    {
        for scan in reversed(bytes.count - 21)
        {
            if try readU32(bytes, scan) != EndSignature
            {
                continue
            }

            let commentLength = cast(u64, try readU16(bytes, scan + 20))
            if scan + 22 + commentLength == bytes.count
            {
                return scan
            }
        }

        return Swag.U64.Max
    }

    // Decodes the central directory entry at `at`, and the length of its record. An entry whose
    // name cleans down to nothing comes back with an empty path, for the caller to skip.
    func readDirectoryEntry(data: [..] const u8, at: u64)->{entry: ZipEntry, length: u64} fail
    {
        var result: #returntype
        if at > data.count or 46 > data.count - at
        {
            fail Errors.InvalidFormatError{texts().err_DirectoryTruncated}
        }

        if try readU32(data, at) != DirectorySignature
        {
            fail Errors.InvalidFormatError{texts().err_EntrySignature}
        }

        let nameLength    = cast(u64, try readU16(data, at + 28))
        let extraLength   = cast(u64, try readU16(data, at + 30))
        let commentLength = cast(u64, try readU16(data, at + 32))
        let totalLength   = 46 + nameLength + extraLength + commentLength
        if totalLength > data.count - at
        {
            fail Errors.InvalidFormatError{texts().err_EntryOverflow}
        }

        result.length = totalLength

        let entry = ref result.entry
        with entry
        {
            .flags            = try readU16(data, at + 8)
            .method           = try readU16(data, at + 10)
            .crc32            = try readU32(data, at + 16)
            .compressedSize   = cast(u64, try readU32(data, at + 20))
            .uncompressedSize = cast(u64, try readU32(data, at + 24))
            .modified         = dosDateTime(try readU16(data, at + 12), try readU16(data, at + 14))
        }

        var diskNumber = cast(u64, try readU16(data, at + 34))
        entry.localOffset = cast(u64, try readU32(data, at + 42))

        let nameBytes  = data[at + 46 until at + 46 + nameLength]
        let extraBytes = data[at + 46 + nameLength until at + 46 + nameLength + extraLength]
        entry.framing.sizes64 = entry.uncompressedSize == Value32Overflow or entry.compressedSize == Value32Overflow
        try applyZip64Extra(extraBytes, ref entry.uncompressedSize, ref entry.compressedSize, ref entry.localOffset, ref diskNumber)
        if diskNumber
        {
            fail Errors.UnsupportedFormatError{texts().err_MultiDiskEntry}
        }

        let decoded = text(nameBytes, cast(bool, entry.flags & FlagUtf8))
        entry.path = cleanPath(decoded)
        if entry.path.isEmpty()
        {
            return result
        }

        entry.framing.nameDigest = Hash.Sha256.compute(nameBytes)
        let creator  = data[at + 5]
        let external = try readU32(data, at + 38)
        let unixMode = external >> 16
        if (creator == CreatorUnix or creator == CreatorMacOs) and unixMode
        {
            entry.unixMode      = cast(u16, unixMode)
            entry.unixModeKnown = true
        }

        if entry.unixModeKnown and (unixMode & UnixTypeMask) == UnixSymbolicLink
        {
            entry.linkKind = .Symbolic
        }

        let hasDirectorySuffix = nameBytes.count and
                                 (nameBytes[nameBytes.count - 1] == '/'_u8 or nameBytes[nameBytes.count - 1] == '\\'_u8)
        entry.isDirectory = not entry.isLink() and (hasDirectorySuffix or cast(bool, external & 0x10))
        return result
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
        if fileSize >= TarBlockSize
        {
            let first = try file.map(0, TarBlockSize)
            if isTarHeader(first.bytes(), fileSize)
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

        // Search backward for an end record that accounts for the trailing comment.
        let tailSize   = Math.min(fileSize, EndSearch)
        let tailOffset = fileSize - tailSize
        let tail       = try file.map(tailOffset, tailSize)
        let bytes      = tail.bytes()
        let endAt      = try findEndRecord(bytes)
        if endAt == Swag.U64.Max
        {
            fail Errors.InvalidFormatError{texts().err_EndMissing}
        }

        let disk      = try readU16(bytes, endAt + 4)
        let startDisk = try readU16(bytes, endAt + 6)
        if disk or startDisk
        {
            fail Errors.UnsupportedFormatError{texts().err_MultiDisk}
        }

        let diskEntries = try readU16(bytes, endAt + 8)
        let allEntries  = try readU16(bytes, endAt + 10)
        if diskEntries != allEntries
        {
            fail Errors.UnsupportedFormatError{texts().err_MultiDisk}
        }

        let commentLength = cast(u64, try readU16(bytes, endAt + 20))
        if commentLength
        {
            result.comment = text(bytes[endAt + 22 until endAt + 22 + commentLength], true)
        }

        // Validate the directory bounds before mapping its entries.
        let directory = try directoryLocation(ref file, tailOffset, bytes, endAt)
        if directory.count > EntryLimit
        {
            fail Errors.UnsupportedFormatError{texts().err_TooManyEntries}
        }

        if directory.size > DirectoryLimit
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
        for directory.count
        {
            var read = try readDirectoryEntry(data, at)
            at += read.length
            if read.entry.path.isEmpty()
            {
                continue
            }

            if not read.entry.isDirectory
            {
                if read.entry.compressedSize > Swag.U64.Max - result.compressedSize or
                   read.entry.uncompressedSize > Swag.U64.Max - result.uncompressedSize
                {
                    fail Errors.InvalidFormatError{texts().err_EntrySizes}
                }

                result.compressedSize   += read.entry.compressedSize
                result.uncompressedSize += read.entry.uncompressedSize
            }

            read.entry.framing.directoryOffset = directory.offset
            result.entries.add(#move read.entry)
        }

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
        return text(bytes.toSlice(), utf8: true)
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
            if entry.uncompressedSize > PreviewLimit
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
            if entry.uncompressedSize > PreviewLimit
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
        let streamed   = entry.method == 8 and (entry.flags & FlagDescriptor) != 0
        var plain:  #returntype
        var packed: Array!{u8}
        if streamed
        {
            plain.reserve(entry.uncompressedSize)
            let write = func|plain = ref plain|(bytes: [..] const u8) fail
            {
                try Zip.checkArchiveCancellation()
                plain.add(bytes)
            }

            try decodeZipDeflate(ref stream, entry, dataOffset, write)
        }
        else
        {
            packed.resize(entry.compressedSize)
            if entry.compressedSize and not (try stream.readExactAt(dataOffset, packed.toSlice()))
            {
                fail Errors.InvalidFormatError{texts().err_PayloadTruncated}
            }
        }

        if checkVersion
        {
            try checkArchiveVersion(expectedVersion, catch stream.version() orelse {})
            stream.close()
        }

        if not streamed
        {
            if entry.method == 0
            {
                plain = #move packed
            }
            else
            {
                plain.reserve(entry.uncompressedSize)
                var inflater: Compress.Inflate
                try inflater.decompress(ref plain, packed.toSlice(), maxOutputSize: entry.uncompressedSize)
            }
        }

        if plain.count != entry.uncompressedSize
        {
            fail Errors.InvalidFormatError{texts().err_SizeMismatch}
        }

        if Hash.Crc32.compute(plain.toSlice()) != entry.crc32
        {
            fail Errors.InvalidFormatError{texts().err_Checksum}
        }

        if sourceRange
        {
            deref sourceRange = {offset: dataOffset, length: entry.compressedSize, known: true}
        }

        return plain
    }

    func validateZipEntry(entry: *const ZipEntry) fail
    {
        if entry.flags & FlagEncrypted
        {
            fail Errors.UnsupportedFormatError{texts().err_Encrypted}
        }

        if entry.uncompressedSize > PreviewLimit
        {
            fail Errors.UnsupportedFormatError{texts().err_EntryTooLarge}
        }

        if entry.compressedSize > PreviewLimit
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
        let limit = Math.min(try stream.size(), entry.framing.directoryOffset)
        if entry.localOffset > limit or 30 > limit - entry.localOffset
        {
            fail Errors.InvalidFormatError{texts().err_LocalOutside}
        }

        var header: [30] u8
        if not (try stream.readExactAt(entry.localOffset, header))
        {
            fail Errors.InvalidFormatError{texts().err_LocalTruncated}
        }

        if try readU32(header, 0) != LocalSignature
        {
            fail Errors.InvalidFormatError{texts().err_LocalSignature}
        }

        if (try readU16(header, 6)) != entry.flags or (try readU16(header, 8)) != entry.method
        {
            fail Errors.InvalidFormatError{texts().err_LocalMethodFlags}
        }

        let nameLength  = cast(u64, try readU16(header, 26))
        let extraLength = cast(u64, try readU16(header, 28))
        let fieldsSize  = nameLength + extraLength
        let headerEnd   = entry.localOffset + 30
        if fieldsSize > limit - headerEnd
        {
            fail Errors.InvalidFormatError{texts().err_LocalFields}
        }

        let dataOffset = headerEnd + fieldsSize
        if entry.compressedSize > limit - dataOffset
        {
            fail Errors.InvalidFormatError{texts().err_PayloadOutside}
        }

        var fields: Array!{u8}
        fields.resize(fieldsSize)
        if fieldsSize and not (try stream.readExactAt(headerEnd, fields.toSlice()))
        {
            fail Errors.InvalidFormatError{texts().err_LocalFields}
        }

        // The digest covers the wire name. Display decoding and path cleanup are independent.
        let digest = Hash.Sha256.compute(fields.toSlice()[until nameLength])
        if Memory.compare(digest.buffer, entry.framing.nameDigest.buffer, #sizeof(Hash.Sha256.Digest))
        {
            fail Errors.InvalidFormatError{texts().err_LocalName}
        }

        let descriptor = (entry.flags & FlagDescriptor) != 0
        let localCrc   = try readU32(header, 14)
        if not zipValueMatches(localCrc, entry.crc32, descriptor)
        {
            fail Errors.InvalidFormatError{texts().err_LocalCrc}
        }

        let sizes64 = try validateLocalSizes(header, fields.toSlice()[nameLength to], entry, descriptor)
        if descriptor
        {
            try validateZipDescriptor(stream, entry, dataOffset + entry.compressedSize, limit, sizes64 or entry.framing.sizes64)
        }

        return dataOffset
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
                let memberWork = Math.min(entry.compressedSize, PreviewLimit) + Math.min(entry.uncompressedSize, PreviewLimit)
                let work       = entry.isZstdTar ? ZstdTarWorkLimit : (entry.isGzip ? GzipWorkLimit : memberWork)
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
    const TarBlockSize      = 512_u64
    const TarExtensionLimit = 1024 * 1024_u64
    const GzipHeaderLimit   = 1024 * 1024_u64
    const GzipInputLimit    = PreviewLimit

    // The expanding byte array can double in capacity and Inflate can reserve SIMD padding.
    const GzipWorkLimit      = GzipInputLimit + 2 * (PreviewLimit + #sizeof(Math.Simd.U8x16))
    const ZstdTarInputLimit  = 64 * 1024 * 1024_u64
    const ZstdTarOutputLimit = 128 * 1024 * 1024_u64

    // Covers decoded capacity growth, the member copy and Core's buffered frame batches.
    const ZstdTarWorkLimit = ZstdTarInputLimit + 3 * ZstdTarOutputLimit + 16 * 1024 * 1024_u64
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

    struct TarOverrides
    {
        path:        String
        linkPath:    String
        size:        u64
        hasPath:     bool
        hasLinkPath: bool
        hasSize:     bool
        hasMtime:    bool
    }

    // Signatures of the records the reader walks.
    const LocalSignature        = 0x04034B50_u32
    const DirectorySignature    = 0x02014B50_u32
    const DescriptorSignature   = 0x08074B50_u32
    const EndSignature          = 0x06054B50_u32
    const Zip64EndSignature     = 0x06064B50_u32
    const Zip64LocatorSignature = 0x07064B50_u32

    // The end record is 22 bytes followed by a comment of at most 64 KiB, so it lies within this
    // distance of the end of the file.
    const EndSearch = 0xFFFF + 22_u64

    // Bounds that keep a hostile directory or entry from exhausting memory: the directory is read
    // whole, and an entry is inflated whole to be previewed.
    const EntryLimit            = 250_000_u64
    const DirectoryLimit        = 512 * 1024 * 1024_u64
    internal const PreviewLimit = 256 * 1024 * 1024_u64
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

    // Recognizes ustar or the first header of a Version 7 TAR, which has no magic field.
    func isTarHeader(bytes: [..] const u8, fileSize: u64)->bool
    {
        if bytes.count < TarBlockSize
        {
            return false
        }

        let header = bytes[until TarBlockSize]
        if tarField(header[257 until 262]) == "ustar"
        {
            return true
        }

        const EndBytes = 2 * TarBlockSize
        let kind = header[156]
        if fileSize < TarBlockSize + EndBytes or
           not header[0] or
           (kind != 0 and kind != '0' and kind != '1' and kind != '2' and kind != '5')
        {
            return false
        }

        for value in header[257 to] where value
        {
            return false
        }

        let size      = catch tarOctal(header[124 until 136]) { return false; }
        let available = (fileSize - TarBlockSize - EndBytes) & ~(TarBlockSize - 1)
        if size > available or ((kind == '1' or kind == '2' or kind == '5') and size)
        {
            return false
        }

        return catch validTarChecksum(header) orelse false
    }

    // Reads an octal TAR number, rejecting base-256 encodings and invalid digits.
    func tarOctal(bytes: [..] const u8)->u64 fail
    {
        var result = 0_u64
        var digits = false
        for byte in bytes
        {
            if byte == 0 or byte == ' '
            {
                continue
            }

            if byte < '0' or byte > '7'
            {
                fail Errors.InvalidFormatError{texts().err_TarNumber}
            }

            digits = true
            if result > (Swag.U64.Max - (byte - '0')) / 8
            {
                fail Errors.InvalidFormatError{texts().err_TarNumber}
            }

            result = result * 8 + (byte - '0')
        }

        if not digits
        {
            return 0
        }

        return result
    }

    // A missing or unreadable optional mode does not prevent listing the TAR member.
    func tarMode(bytes: [..] const u8)->{mode: u16, known: bool}
    {
        var result: #returntype
        if not Latin1.trim(tarField(bytes)).count
        {
            return result
        }

        let mode = catch tarOctal(bytes) { return result; }
        if mode <= Swag.U16.Max
        {
            result.mode  = cast(u16, mode)
            result.known = true
        }

        return result
    }

    // The twelve-byte field bounds the octal second count well within the calendar range.
    func tarDateTime(bytes: [..] const u8)->Time.DateTime
    {
        var result: #returntype
        let field = cast([..] const u8, Latin1.trim(tarField(bytes)))
        if not field.count
        {
            return result
        }

        for byte in field where byte < '0' or byte > '7'
        {
            return result
        }

        let seconds = catch tarOctal(field) { return result; }
        let epoch   = Time.Timestamp.fromDateTime({1970, 1, 1})
        let stamp   = Time.Timestamp.fromTicks(epoch.ticks + seconds * Time.TicksPerSecond)
        return stamp.toDateTime().toLocal()
    }

    func tarField(bytes: [..] const u8)->string
    {
        var length = 0_u64
        while length < bytes.count and bytes[length] != 0
        {
            length += 1
        }

        return cast(string, bytes[until length])
    }

    func tarDecimal(bytes: [..] const u8)->u64 fail
    {
        if not bytes.count
        {
            fail Errors.InvalidFormatError{texts().err_TarExtended}
        }

        var result = 0_u64
        for byte in bytes
        {
            if byte < '0' or byte > '9' or result > (Swag.U64.Max - (byte - '0')) / 10
            {
                fail Errors.InvalidFormatError{texts().err_TarExtended}
            }

            result = result * 10 + (byte - '0')
        }

        return result
    }

    // Reads bounded POSIX PAX records and detects modification times that supersede the TAR field.
    func tarPaxOverrides(bytes: [..] const u8)->TarOverrides fail
    {
        var result: #returntype
        var at = 0_u64
        while at < bytes.count
        {
            var length = 0_u64
            var digits = 0_u64
            while at + digits < bytes.count and bytes[at + digits] != ' '
            {
                let byte = bytes[at + digits]
                if byte < '0' or byte > '9' or length > (Swag.U64.Max - (byte - '0')) / 10
                {
                    fail Errors.InvalidFormatError{texts().err_TarExtended}
                }

                length = length * 10 + (byte - '0')
                digits += 1
            }

            if not digits or
               at + digits >= bytes.count or
               length <= digits + 2 or
               length > bytes.count - at
            {
                fail Errors.InvalidFormatError{texts().err_TarExtended}
            }

            let end = at + length
            if bytes[end - 1] != '\n'
            {
                fail Errors.InvalidFormatError{texts().err_TarExtended}
            }

            let keyAt    = at + digits + 1
            var equalsAt = keyAt
            while equalsAt < end - 1 and bytes[equalsAt] != '='
            {
                equalsAt += 1
            }

            if equalsAt == keyAt or equalsAt >= end - 1
            {
                fail Errors.InvalidFormatError{texts().err_TarExtended}
            }

            let key   = cast(string, bytes[keyAt until equalsAt])
            let value = bytes[equalsAt + 1 until end - 1]
            if key == "path"
            {
                if not Utf8.isValid(value)
                {
                    fail Errors.InvalidFormatError{texts().err_TarPath}
                }

                for byte in value
                {
                    result.path += byte
                }

                result.hasPath = true
            }
            else if key == "linkpath"
            {
                if value.count > LinkTargetLimit
                {
                    fail Errors.UnsupportedFormatError{texts().err_TarLinkLimit}
                }

                if not Utf8.isValid(value)
                {
                    fail Errors.InvalidFormatError{texts().err_TarExtended}
                }

                result.linkPath    = cast(string, value)
                result.hasLinkPath = true
            }
            else if key == "size"
            {
                result.size    = try tarDecimal(value)
                result.hasSize = true
            }
            else if key == "mtime"
            {
                result.hasMtime = true
            }

            at = end
        }

        return result
    }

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
            let remaining = PreviewLimit - result.bytes.count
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
                result.name = text(encoded[member.nameOffset until member.nameOffset + member.nameSize], false)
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
        let packed = try readCompressedFile(file, version, GzipInputLimit, texts().err_GzipTooLarge, texts().err_GzipEntryChanged)
        return try decodeGzip(packed.toSlice())
    }

    func decodeZstdTarFile(file: *File.FileStream, version: File.Version)->Array!{u8} fail
    {
        let packed = try readCompressedFile(file, version, ZstdTarInputLimit, texts().err_ZstdTarTooLarge, texts().err_ArchiveChanged)
        try checkArchiveCancellation()
        var decoded: Array!{u8}
        switch streamCodec(packed.toSlice())
        {
        case 1:  decoded = #move try Compress.Bzip2.decompress(packed.toSlice(), ZstdTarOutputLimit)
        case 2:  decoded = #move try Compress.Xz.decompress(packed.toSlice(), ZstdTarOutputLimit)
        default: decoded = #move try Compress.Zstd.decompress(packed.toSlice(), ZstdTarOutputLimit)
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

        let generation = pool ? try pool.reserveListingWork(ZstdTarWorkLimit) : 0_u64
        defer pool?.releaseListingWork(ZstdTarWorkLimit)
        let size    = try file.size()
        var decoded = try decodeZstdTarFile(ref file, version)
        let codec   = try streamCodecOfFile(fileName)
        if not isTarHeader(decoded.toSlice(), decoded.count)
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

        let generation = pool ? try pool.reserveListingWork(GzipWorkLimit) : 0_u64
        defer pool?.releaseListingWork(GzipWorkLimit)
        var decoded = try decodeGzipFile(ref file, version)
        if isTarHeader(decoded.bytes.toSlice(), decoded.bytes.count)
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

    // Validates one POSIX header checksum, treating its checksum field as eight spaces.
    func validTarChecksum(header: [..] const u8)->bool fail
    {
        let checksum = header[148 until 156]
        let expected = try tarOctal(checksum)
        const VectorSize = #sizeof(Math.Simd.U8x32)
        let blocks = header.count / VectorSize
        var actual: u64
        for block in blocks
        {
            actual += Math.Simd.sumWide(Math.Simd.loadWide(header.buffer + block * VectorSize))
        }

        for byte in header[blocks * VectorSize to]
        {
            actual += byte
        }

        // The stored digits contribute as eight spaces, regardless of their encoding.
        actual += checksum.count * 32
        for byte in checksum
        {
            actual -= byte
        }

        return expected == actual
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
        let fileSize    = bytes.count
        var result:     #returntype
        var at          = 0_u64
        var entryCount  = 0_u64
        var linkBytes   = 0_u64
        var zeroHeaders = 0_u8
        var globalPax:  TarOverrides
        var pendingPax: TarOverrides
        while at <= fileSize and TarBlockSize <= fileSize - at
        {
            try checkArchiveCancellation()
            let header  = bytes[at until at + TarBlockSize]
            var allZero = true
            for byte in header where byte
            {
                allZero = false
            }

            if allZero
            {
                zeroHeaders += 1
                at += TarBlockSize
                if zeroHeaders >= 2
                {
                    break
                }

                continue
            }

            zeroHeaders = 0
            if not try validTarChecksum(header)
            {
                fail Errors.InvalidFormatError{texts().err_TarChecksum}
            }

            let name         = tarField(header[0 until 100])
            let prefix       = tarField(header[345 until 500])
            var path: String = name
            if prefix.count
            {
                path = Format.toString("%/%", prefix, name)
            }

            let kind     = header[156]
            let linkKind = kind == '1' ? LinkKind.Hard : (kind == '2' ? LinkKind.Symbolic : LinkKind.None)
            if kind != 0 and
               kind != '0' and
               kind != '5' and
               kind != 'x' and
               kind != 'g' and
               linkKind == .None
            {
                fail Errors.UnsupportedFormatError{Errors.mkString(Format.toString(texts().err_TarType, kind))}
            }

            let headerSize = try tarOctal(header[124 until 136])
            if headerSize > fileSize - at - TarBlockSize
            {
                fail Errors.InvalidFormatError{texts().err_TarPayloadOutside}
            }

            let dataAt       = at + TarBlockSize
            let headerPadded = headerSize > Swag.U64.Max - (TarBlockSize - 1) ?
                               Swag.U64.Max : (headerSize + TarBlockSize - 1) & ~(TarBlockSize - 1)
            if headerPadded > fileSize - dataAt
            {
                fail Errors.InvalidFormatError{texts().err_TarPayloadOutside}
            }

            if kind == 'x' or kind == 'g'
            {
                if headerSize > TarExtensionLimit
                {
                    fail Errors.UnsupportedFormatError{texts().err_TarExtended}
                }

                let overrides = try tarPaxOverrides(bytes[dataAt until dataAt + headerSize])
                if kind == 'g'
                {
                    globalPax.hasMtime = globalPax.hasMtime or overrides.hasMtime
                    if overrides.hasPath
                    {
                        globalPax.path    = #move overrides.path
                        globalPax.hasPath = true
                    }

                    if overrides.hasLinkPath
                    {
                        globalPax.linkPath = #move overrides.linkPath
                    }

                    if overrides.hasSize
                    {
                        globalPax.size    = overrides.size
                        globalPax.hasSize = true
                    }
                }
                else
                {
                    pendingPax.hasMtime = pendingPax.hasMtime or overrides.hasMtime
                    if overrides.hasPath
                    {
                        pendingPax.path    = #move overrides.path
                        pendingPax.hasPath = true
                    }

                    if overrides.hasLinkPath
                    {
                        pendingPax.linkPath    = #move overrides.linkPath
                        pendingPax.hasLinkPath = true
                    }

                    if overrides.hasSize
                    {
                        pendingPax.size    = overrides.size
                        pendingPax.hasSize = true
                    }
                }

                at = dataAt + headerPadded
                continue
            }

            if not Utf8.isValid(path.toSlice())
            {
                fail Errors.InvalidFormatError{texts().err_TarPath}
            }

            if globalPax.hasPath
            {
                path = globalPax.path.toString()
            }

            if pendingPax.hasPath
            {
                path = pendingPax.path.toString()
            }

            var size = pendingPax.hasSize ? pendingPax.size : globalPax.hasSize ? globalPax.size : headerSize
            var target: String
            if linkKind != .None
            {
                if headerSize or size
                {
                    fail Errors.InvalidFormatError{texts().err_TarLinkPayload}
                }

                let override = pendingPax.hasLinkPath ? pendingPax.linkPath.toString() : globalPax.linkPath.toString()
                if override.count
                {
                    target = override
                }
                else
                {
                    target = text(cast([..] const u8, tarField(header[157 until 257])), utf8: true)
                }
            }

            let useHeaderTime = not globalPax.hasMtime and not pendingPax.hasMtime
            pendingPax = {}
            if kind == '5'
            {
                size = 0
            }

            if size > fileSize - dataAt
            {
                fail Errors.InvalidFormatError{texts().err_TarPayloadOutside}
            }

            let padded = size > Swag.U64.Max - (TarBlockSize - 1) ?
                         Swag.U64.Max : (size + TarBlockSize - 1) & ~(TarBlockSize - 1)
            if padded > fileSize - dataAt
            {
                fail Errors.InvalidFormatError{texts().err_TarPayloadOutside}
            }

            let directory = kind == '5' or Utf8.endsWith(path, "/")
            path = cleanPath(path)
            if not path.isEmpty()
            {
                // Entries own their targets, including repeated uses of a global PAX value.
                if target.count > DirectoryLimit - linkBytes
                {
                    fail Errors.UnsupportedFormatError{texts().err_TarLinkLimit}
                }

                linkBytes += target.count
                var entry: ZipEntry
                entry.path             = path
                entry.localOffset      = at
                entry.dataOffset       = dataAt
                entry.compressedSize   = kind == '5' ? 0 : size
                entry.uncompressedSize = kind == '5' ? 0 : size
                entry.isDirectory      = directory
                entry.isTar            = true
                entry.linkKind         = linkKind
                entry.tarLinkTarget    = #move target
                let mode = tarMode(header[100 until 108])
                entry.unixMode      = mode.mode
                entry.unixModeKnown = mode.known
                if useHeaderTime
                {
                    entry.modified = tarDateTime(header[136 until 148])
                }

                if not entry.isDirectory
                {
                    if size > Swag.U64.Max - result.uncompressedSize or
                       size > Swag.U64.Max - result.compressedSize
                    {
                        fail Errors.InvalidFormatError{texts().err_TarNumber}
                    }

                    result.uncompressedSize += size
                    result.compressedSize   += size
                }

                result.entries.add(#move entry)
                entryCount += 1
                if entryCount > EntryLimit
                {
                    fail Errors.UnsupportedFormatError{texts().err_TooManyEntries}
                }
            }

            at = dataAt + padded
        }

        if zeroHeaders < 2 or result.entries.isEmpty()
        {
            fail Errors.InvalidFormatError{texts().err_TarEnd}
        }

        result.entries.sort(func(a, b) => Text.compareNames(a.path.toSlice(), b.path.toSlice(), {natural: false}))
        return result
    }

    // A size, offset, or count saturated at its field's maximum is stored in the ZIP64 extra field.
    const Value32Overflow = 0xFFFF_FFFF_u64
    const Value16Overflow = 0xFFFF_u64

    // The upper half of code page 437, the encoding of names stored without the UTF-8 flag.
    const Cp437High: [128] rune = [
        0x00C7, 0x00FC, 0x00E9, 0x00E2, 0x00E4, 0x00E0, 0x00E5, 0x00E7, 0x00EA, 0x00EB, 0x00E8, 0x00EF, 0x00EE, 0x00EC, 0x00C4, 0x00C5,
        0x00C9, 0x00E6, 0x00C6, 0x00F4, 0x00F6, 0x00F2, 0x00FB, 0x00F9, 0x00FF, 0x00D6, 0x00DC, 0x00A2, 0x00A3, 0x00A5, 0x20A7, 0x0192,
        0x00E1, 0x00ED, 0x00F3, 0x00FA, 0x00F1, 0x00D1, 0x00AA, 0x00BA, 0x00BF, 0x2310, 0x00AC, 0x00BD, 0x00BC, 0x00A1, 0x00AB, 0x00BB,
        0x2591, 0x2592, 0x2593, 0x2502, 0x2524, 0x2561, 0x2562, 0x2556, 0x2555, 0x2563, 0x2551, 0x2557, 0x255D, 0x255C, 0x255B, 0x2510,
        0x2514, 0x2534, 0x252C, 0x251C, 0x2500, 0x253C, 0x255E, 0x255F, 0x255A, 0x2554, 0x2569, 0x2566, 0x2560, 0x2550, 0x256C, 0x2567,
        0x2568, 0x2564, 0x2565, 0x2559, 0x2558, 0x2552, 0x2553, 0x256B, 0x256A, 0x2518, 0x250C, 0x2588, 0x2584, 0x258C, 0x2590, 0x2580,
        0x03B1, 0x00DF, 0x0393, 0x03C0, 0x03A3, 0x03C3, 0x00B5, 0x03C4, 0x03A6, 0x0398, 0x03A9, 0x03B4, 0x221E, 0x03C6, 0x03B5, 0x2229,
        0x2261, 0x00B1, 0x2265, 0x2264, 0x2320, 0x2321, 0x00F7, 0x2248, 0x00B0, 0x2219, 0x00B7, 0x221A, 0x207F, 0x00B2, 0x25A0, 0x00A0]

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

    func zipValueMatches(local, central: u64, descriptor: bool)->bool => local == central or (descriptor and local == 0)

    func validateLocalSizes(header, extra: [..] const u8, entry: *const ZipEntry, descriptor: bool)->bool fail
    {
        let packed  = cast(u64, try readU32(header, 18))
        let plain   = cast(u64, try readU32(header, 22))
        let wide    = try zip64Extra(extra)
        let sizes64 = packed == Value32Overflow or plain == Value32Overflow or (descriptor and wide.count >= 16)
        if (packed != Value32Overflow and not zipValueMatches(packed, entry.compressedSize, descriptor)) or
           (plain != Value32Overflow and not zipValueMatches(plain, entry.uncompressedSize, descriptor))
        {
            fail Errors.InvalidFormatError{texts().err_LocalSizes}
        }

        if sizes64
        {
            if wide.count < 16
            {
                fail Errors.InvalidFormatError{texts().err_LocalZip64Sizes}
            }

            if not zipValueMatches(try readU64(wide, 0), entry.uncompressedSize, descriptor) or
               not zipValueMatches(try readU64(wide, 8), entry.compressedSize, descriptor)
            {
                fail Errors.InvalidFormatError{texts().err_LocalSizes}
            }
        }

        return sizes64
    }

    func validateZipDescriptor(stream: *File.FileStream, entry: *const ZipEntry, at, limit: u64, sizes64: bool) fail
    {
        var buffer: [24] u8
        let size  = sizes64 ? 20_u64 : 12_u64
        let bytes = buffer[until Math.min(limit - at, size + 4)]
        if bytes.count < size or not (try stream.readExactAt(at, bytes))
        {
            fail Errors.InvalidFormatError{texts().err_DescriptorTruncated}
        }

        // The first word can be the unsigned descriptor's CRC, even when it equals the signature.
        if try zipDescriptorMatches(bytes[until size], entry, sizes64)
        {
            return
        }

        if (try readU32(bytes, 0)) == DescriptorSignature
        {
            if bytes.count < size + 4
            {
                fail Errors.InvalidFormatError{texts().err_DescriptorTruncated}
            }

            if try zipDescriptorMatches(bytes[4 to], entry, sizes64)
            {
                return
            }
        }

        fail Errors.InvalidFormatError{texts().err_DescriptorMismatch}
    }

    func zipDescriptorMatches(bytes: [..] const u8, entry: *const ZipEntry, sizes64: bool)->bool fail
    {
        if (try readU32(bytes, 0)) != entry.crc32
        {
            return false
        }

        let packed = sizes64 ? (try readU64(bytes, 4)) : cast(u64, try readU32(bytes, 4))
        let plain  = sizes64 ? (try readU64(bytes, 12)) : cast(u64, try readU32(bytes, 8))
        return packed == entry.compressedSize and plain == entry.uncompressedSize
    }

    func zip64Extra(extra: [..] const u8)->[..] const u8 fail
    {
        var at: u64
        while at + 4 <= extra.count
        {
            let kind   = try readU16(extra, at)
            let length = cast(u64, try readU16(extra, at + 2))
            at += 4
            if length > extra.count - at
            {
                fail Errors.InvalidFormatError{texts().err_ExtraField}
            }

            if kind == 1
            {
                return extra[at until at + length]
            }

            at += length
        }

        return extra[until 0]
    }

    // Replaces each saturated directory field with its required ZIP64 extra-field value.
    func applyZip64Extra(extra: [..] const u8, plain, packed, local, disk: *u64) fail
    {
        let wide = try zip64Extra(extra)
        var at: u64
        if deref plain == Value32Overflow
        {
            if wide.count - at < 8
            {
                fail Errors.InvalidFormatError{texts().err_Zip64Uncompressed}
            }

            deref plain = try readU64(wide, at)
            at += 8
        }

        if deref packed == Value32Overflow
        {
            if wide.count - at < 8
            {
                fail Errors.InvalidFormatError{texts().err_Zip64Compressed}
            }

            deref packed = try readU64(wide, at)
            at += 8
        }

        if deref local == Value32Overflow
        {
            if wide.count - at < 8
            {
                fail Errors.InvalidFormatError{texts().err_Zip64Offset}
            }

            deref local = try readU64(wide, at)
            at += 8
        }

        if deref disk == Value16Overflow
        {
            if wide.count - at < 4
            {
                fail Errors.InvalidFormatError{texts().err_Zip64Disk}
            }

            deref disk = try readU32(wide, at)
        }
    }

    // Returns where the central directory lies and how many entries it holds.
    //
    // `tail` is the mapped end of the file starting at `tailOffset`, and `endAt` locates the end
    // record inside it. A saturated field sends the lookup through the ZIP64 locator and end record.
    func directoryLocation(file: *File.MappedFile,
                           tailOffset: u64,
                           tail: [..] const u8,
                           endAt: u64)->{ offset, size, count: u64 } fail
    {
        with var result: #returntype
        {
            .count  = cast(u64, try readU16(tail, endAt + 10))
            .size   = cast(u64, try readU32(tail, endAt + 12))
            .offset = cast(u64, try readU32(tail, endAt + 16))
        }

        if result.count != Value16Overflow and
           result.size != Value32Overflow and
           result.offset != Value32Overflow
        {
            return result
        }

        if tailOffset + endAt < 20
        {
            fail Errors.InvalidFormatError{texts().err_Zip64Locator}
        }

        let locatorOffset = tailOffset + endAt - 20
        let locator       = try file.map(locatorOffset, 20)
        if try readU32(locator.bytes(), 0) != Zip64LocatorSignature
        {
            fail Errors.InvalidFormatError{texts().err_Zip64Locator}
        }

        if try readU32(locator.bytes(), 4) or try readU32(locator.bytes(), 16) != 1
        {
            fail Errors.UnsupportedFormatError{texts().err_Zip64MultiDisk}
        }

        let recordOffset = try readU64(locator.bytes(), 8)
        let fileSize     = try file.size()
        if recordOffset > fileSize or 56 > fileSize - recordOffset
        {
            fail Errors.InvalidFormatError{texts().err_Zip64EndOutside}
        }

        let record = try file.map(recordOffset, 56)
        if try readU32(record.bytes(), 0) != Zip64EndSignature
        {
            fail Errors.InvalidFormatError{texts().err_Zip64EndSignature}
        }

        if try readU32(record.bytes(), 16) or try readU32(record.bytes(), 20)
        {
            fail Errors.UnsupportedFormatError{texts().err_Zip64MultiDisk}
        }

        if try readU64(record.bytes(), 24) != try readU64(record.bytes(), 32)
        {
            fail Errors.UnsupportedFormatError{texts().err_Zip64MultiDisk}
        }

        result.count  = try readU64(record.bytes(), 32)
        result.size   = try readU64(record.bytes(), 40)
        result.offset = try readU64(record.bytes(), 48)
        return result
    }
}
