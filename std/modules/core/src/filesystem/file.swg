#global public
#global namespace File
#global #[Swag.StrictSafety]

using Core.Errors

// Origin of a seek offset in a file stream.
enum SeekOrigin
{
    Begin       // Seek from the beginning of the file
    Current     // Seek from the current position
    End         // Seek from the end of the file
}

// Access requested when opening a file.
#[Swag.EnumFlags]
enum FileAccess
{
    Read      // Read access
    Write     // Write access
    ReadWrite = Read | Write     // Read and write access
}

// What opening a file does when the file exists or is missing.
enum FileMode
{
    Append           // Opens the file if it exists and moves the position to its end, or creates a new file
    Create           // Creates a new file, overwriting if it already exists
    CreateNew        // Creates a new file, fails if the file already exists
    Open             // Opens an existing file
    OpenOrCreate     // Opens the file if it exists, otherwise creates a new one
    Truncate         // Opens an existing file and truncates its content to zero length
}

// Windows sharing permissions and cross-platform handle inheritance.
//
// Windows enforces the requested read, write and delete sharing permissions. Linux uses POSIX
// sharing: `Zero`, `Read`, `Write` and `Delete` impose no exclusion on other handles, renames or
// unlinking. Filesystem permissions still apply; these flags are not a portable locking API.
// `Inheritable` permits the descriptor to survive exec on Linux; otherwise it is opened with
// close-on-exec atomically. A fork still inherits open descriptors until exec or an explicit close.
#[Swag.EnumFlags]
enum FileShare
{
    Zero = 0        // No sharing on Windows; ordinary POSIX sharing on Linux
    Delete          // Allows deletion by others on Windows
    Inheritable     // Allows inheritance by child programs
    Read            // Allows shared read access on Windows
    Write           // Allows shared write access on Windows
    ReadWrite = Read | Write     // Allows shared read and write access on Windows
}

// Deletes `fullName` permanently after enforcing the process sandbox.
func delete(fullName: string) fail
{
    try Env.guardWrite(fullName, followFinalEntry: false)
    try deleteNative(fullName)
}

// Moves `oldName` to `newName`, replacing the destination when it exists.
//
// On Linux both paths must be on the same filesystem; a cross-filesystem move reports an OS error.
func move(newName, oldName: string) fail
{
    try move(newName, oldName, true)
}

// Moves a file with explicit control of destination replacement.
//
// When `replace` is false, an existing destination causes failure and is preserved.
func move(newName, oldName: string, replace: bool) fail
{
    try Env.guardWrite(oldName, followFinalEntry: false)
    try Env.guardWrite(newName, followFinalEntry: false)
    try moveNative(newName, oldName, replace)
}

// Sets the last write time of `fullName` to now, after enforcing the process sandbox.
func touch(fullName: string) fail
{
    try Env.guardWrite(fullName)
    try touchNative(fullName)
}

// Opens a file with the requested creation, access, and sharing policy.
//
// Linux uses the POSIX sharing contract documented by [[Core.File.FileShare]]. New files use
// permissions 0666 filtered by the process umask. `Create` and `Truncate` require write access.
// Invalid mode, access, and sharing values fail with [[Core.Errors.BadParameterError]]. Directory
// handles are rejected before ownership is returned.
// `Append` moves the initial cursor to the end but permits later explicit seeks.
func open(fullName: string, mode: FileMode, access: FileAccess, share: FileShare)->FileStream fail
    where result from nothing
    where locks Core
{
    if not access.has(.Read) and not access.has(.Write)
    {
        fail BadParameterError{"file access must request reading, writing, or both"}
    }

    if (access & ~FileAccess.ReadWrite) != cast(FileAccess, 0)
    {
        fail BadParameterError{"file access contains an unknown flag"}
    }

    let validShare = FileShare.ReadWrite | .Delete | .Inheritable
    if (share & ~validShare) != .Zero
    {
        fail BadParameterError{"file sharing contains an unknown flag"}
    }

    if mode != .Append and
       mode != .Create and
       mode != .CreateNew and
       mode != .Open and
       mode != .OpenOrCreate and
       mode != .Truncate
    {
        fail BadParameterError{"file mode is invalid"}
    }

    let memory = memoryFileData(fullName)
    if memory.version.host == .Memory
    {
        if mode != .Open or access != .Read
        {
            fail BadParameterError{"memory files are read-only"}
        }

        return openMemoryStream(fullName, ref memory)
    }

    if mode != .Open or access.has(.Write)
    {
        try Env.guardWrite(fullName)
    }

    if (mode == .Create or mode == .Truncate) and not access.has(.Write)
    {
        fail BadParameterError{"creating or truncating a file requires write access"}
    }

    let canRead  = access.has(.Read)
    let canWrite = access.has(.Write)
    let handle   = try openNative(fullName, mode, access, share)

    var result: #returntype
    result.open(fullName, handle, canRead, canWrite, true)
    if mode == .Append
    {
        try result.seek(.End, 0)
    }

    return result
}

// Opens an existing file for shared reading.
func openRead(fullName: string)->FileStream fail
    where locks Core
    where result from nothing => try open(fullName, .Open, .Read, .Read)

// The host cannot reopen the regular file without following its path again.
struct RegularFileAccessUnavailableError
{
    public using base: Swag.BaseError     // Embedded base state.
}

// Opens an existing regular file for reading, sharing read, write and delete access on Windows.
//
// Symbolic links are followed. On Linux the target is inspected before it is opened for
// reading, using procfs to reopen the same regular file without following a replacement path.
// If procfs is unavailable, the call reports [[Core.File.RegularFileAccessUnavailableError]].
// Other file types are rejected. The stream retains the opened object until it closes.
func openReadRegular(fullName: string)->FileStream fail
    where result from nothing
{
    let memory = memoryFileData(fullName)
    if memory.version.host == .Memory
    {
        return openMemoryStream(fullName, ref memory)
    }

    let handle = try openReadRegularNative(fullName)
    var result: #returntype
    result.open(fullName, handle, true, false, true)
    return result
}

// Opens a read-only stream that releases the file between operations.
//
// Each read, seek, or size query reopens the path with read, write, and delete sharing. The
// cursor survives between calls, but the file may be replaced, truncated, or removed; subsequent
// operations observe the current path and can fail. No native handle is retained while idle,
// so even an exclusive Windows writer can save the source. This is not a consistent snapshot.
func openReadLive(fullName: string)->FileStream fail
    where result from nothing
{
    var result = try open(fullName, .Open, .Read, .ReadWrite | .Delete)
    if result.isMemory()
    {
        return result
    }

    result.close()
    result.liveRead = true
    return result
}

// Creates or replaces a file for writing.
//
// Windows opens exclusively. Linux permits other handles and unlinking under POSIX sharing.
func openWrite(fullName: string)->FileStream fail
    where result from nothing => try open(fullName, .Create, .Write, .Zero)

// Reads a whole UTF-8 file and returns its text.
//
// A leading byte-order mark is skipped. Invalid UTF-8 fails with
// [[Core.Errors.InvalidFormatError]]. When `normalizeEol` is true, every line ends with a single
// `\n`, including the last one.
func readAllText(fullName: string, normalizeEol = false)->String fail
    where locks Core
{
    var result: #returntype = try readWholeUtf8(fullName, strict: true, extraBytes: normalizeEol ? 1 : 0)
    if normalizeEol and result.length
    {
        normalizeFileEol(ref result)
    }

    return result
}

private func normalizeFileEol(text: *String)
{
    let bytes  = text.toSlice()
    let end    = text.length
    var source = 0_u64
    var target = 0_u64
    while source < end
    {
        let remaining = bytes[source until end]
        let cr        = Utf8.indexOf(remaining, '\r')
        let count     = Math.min(cr, remaining.count)
        if target != source
        {
            Slice.copyOverlapping(bytes[target until target + count], remaining[until count])
        }

        source, target += count
        if source == end
        {
            break
        }

        bytes[target]  = '\n'
        source, target += 1
        if source < end and bytes[source] == '\n'
        {
            source += 1
        }
    }

    let isEnded = bytes[target - 1] == '\n'
    text.truncate(target)
    if not isEnded
    {
        text.append('\n'_u8)
    }
}

// Reads a whole file using `encoding` and returns its UTF-8 text.
//
// A leading byte-order mark for `encoding` is skipped. Malformed encoded sequences become the
// replacement character, following [[Core.Text.decode]]. File access failures are reported.
func readAllText(fullName: string, encoding: Text.Encoding)->String fail
    where locks Core
{
    if encoding == .Utf8
    {
        return try readWholeUtf8(fullName, strict: false)
    }

    var stream = try openRead(fullName)
    let length = try stream.size()
    return try readTranscodedText(ref stream, encoding, length)
}

private func readTranscodedText(stream: *FileStream, encoding: Text.Encoding, length: u64)->String fail
{
    const WindowSize = 256 * 1024
    const InlineRead = 64
    let bomLength = Text.bomLength(encoding)
    var probe: [InlineRead + 1] u8
    var count: u64
    if length <= InlineRead
    {
        if length
        {
            count = try stream.read(probe[until length])
        }

        let extra = try stream.read(probe[count until count + 1])
        if not extra
        {
            if not count
            {
                return {}
            }

            let source = probe[until count]
            let start  = Text.hasBom(source, encoding) ? bomLength : 0_u64
            return Text.decode(source[start until count], encoding)
        }

        count += extra
    }

    let window = count ? WindowSize : Math.clamp(length, 256_u64, WindowSize)
    var buffer: Array!{u8}
    buffer.reserve(window)
    buffer.add(probe[until count])
    discard try stream.appendTo(ref buffer, window - count)
    var result: String
    if not buffer.count
    {
        return result
    }

    while buffer.count < bomLength
    {
        if not try stream.appendTo(ref buffer, window - buffer.count)
        {
            break
        }
    }

    var start = Text.hasBom(buffer.toSlice(), encoding) ? bomLength : 0_u64
    if length > window
    {
        // Reserve the worst case for a bounded size hint so normal files need one allocation.
        let inputHint     = Math.min(length, 64 * 1024 * 1024)
        let unitBytes     = Text.unitSize(encoding)
        let outputPerUnit = encoding == .Windows1252 ? 3_u64 : 4_u64

        // Leave room for a partial final unit's replacement and the zero terminator.
        result.reserve(inputHint / unitBytes * outputPerUnit + 4)
    }

    for
    {
        let storage  = buffer.toSlice()
        let content  = storage[start until]
        let complete = Text.completeEncodedPrefix(content, encoding)
        Text.appendEncodedUnits(ref result, content[until complete], encoding)
        let carry = content.count - complete
        Slice.copyOverlapping(storage[until carry], content[complete until])
        buffer.truncate(carry)
        if not try stream.appendTo(ref buffer, window - carry)
        {
            if carry
            {
                let tail = Text.decode(buffer.toSlice(), encoding)
                result.append(tail.toString())
            }

            return result
        }

        start = 0
    }
}

// Reads a whole UTF-8 file and returns its lines, without their end-of-line characters.
//
// A leading byte-order mark is skipped. Invalid UTF-8 fails with
// [[Core.Errors.InvalidFormatError]].
func readAllLines(fullName: string)->Array!{String} fail
    where locks Core
{
    var reader: TextReader
    try reader.open(fullName)

    var result: #returntype
    var line:   String
    while try reader.readLine(ref line)
    {
        result.add(#move line)
    }

    return result
}

// Runs `stmt` for each line of a UTF-8 file, read one at a time.
//
// A leading byte-order mark is skipped. Invalid UTF-8 fails with
// [[Core.Errors.InvalidFormatError]]. The block receives `line`, the address of a buffer reused
// from one line to the next: copy the text to keep it beyond the iteration.
#[Swag.Macro]
func readEachLine(fullName: string, stmt: #code(var line: *String)) fail
{
    var reader: TextReader
    try reader.open(fullName)

    var buffer: String
    while try reader.readLine(ref buffer)
    {
        #inject(stmt, line = ref buffer)
    }
}

// Reads `fullName` to the end and returns its bytes.
//
// Fails with [[Core.Errors.OverflowError]] if its reported size or the bytes read exceed
// `maxBytes`. A file with a reported size of zero can still contain data.
func readAllBytes(fullName: string, maxBytes: u64 = Swag.U64.Max)->Array!{u8} fail
    where locks Core
{
    var result: #returntype
    try readWholeFile(fullName, ref result, maxBytes)
    return result
}

private func readWholeUtf8(fullName: string, strict: bool, extraBytes = 0_u64)->String fail
    where locks Core
{
    var result: #returntype
    try readWholeFile(fullName, ref result, Swag.U64.Max, extraBytes)

    let bytes = result.toSlice()
    let skip  = Text.hasBom(bytes, .Utf8) ? Text.bomLength(.Utf8) : 0_u64
    if skip == bytes.count
    {
        result = String{}
    }
    else
    {
        let content = bytes[skip until bytes.count]
        let prefix  = Utf8.validPrefixLength(content)
        if prefix != content.count
        {
            if strict
            {
                fail InvalidFormatError{"file content is not valid UTF-8"}
            }

            let decoded = Text.repairUtf8(content, prefix)
            result = #move decoded
        }
        else if skip
        {
            let count = content.count
            Slice.copyOverlapping(bytes[until count], content)
            result.truncate(count)
        }
    }

    return result
}

private func readWholeFile!{Buffer}(fullName: string, output: *Buffer, maxBytes: u64, extraBytes = 0_u64) fail
    where locks Core
{
    var stream = try openRead(fullName)
    let length = try stream.size()
    try readRemainingFile(ref stream, output, cast([..] const u8, ""), length, maxBytes, extraBytes)
}

// Reads a buffered prefix and then the physical stream tail into the same owned output.
internal func readRemainingFile!{Buffer}(stream: *FileStream, output: *Buffer, prefix: [..] const u8, length, maxBytes: u64, extraBytes = 0_u64) fail
    where ends output
    where locks Core
{
    let reserved = extraBytes + (Buffer == String ? 1_u64 : 0_u64)
    let limit    = Math.min(maxBytes, Swag.U64.Max - reserved)
    if prefix.count > limit or length > limit - prefix.count
    {
        fail OverflowError{"file size exceeds the byte limit"}
    }

    output.truncate(0)
    if length or prefix.count
    {
        output.reserve(prefix.count + length + reserved)
        #[Swag.Trusted("The prefix covers all the new bytes")]
        {
            Slice.copy(output.emplaceSlice(prefix.count), prefix)
        }

        if length
        {
            discard try stream.appendTo(output, length)
        }
    }

    // Read a block first: some zero-size pseudo-files expose their contents only when the
    // caller's initial buffer can hold the complete response.
    for
    {
        let count = output.toSlice().count
        if count == limit
        {
            var byte: [1] u8
            if try stream.read(byte)
            {
                fail OverflowError{"file content exceeds the byte limit"}
            }

            break
        }

        let capacity = output.capacity ? output.capacity - reserved : 0_u64
        if count == capacity
        {
            let growth = Math.min(limit - count, Math.max(4096_u64, capacity))
            output.reserve(count + growth + reserved)
        }

        let end = Math.min(output.capacity - reserved, limit)
        if not try stream.appendTo(output, end - count)
        {
            break
        }
    }
}

// Creates or replaces a file with all of `buffer` and returns the number of bytes written.
#[Swag.Discardable]
func writeAllBytes(fullName: string, buffer: [..] const u8)->u64 fail
{
    var stream = try openWrite(fullName)
    try stream.writeAll(buffer)
    try stream.closeChecked()
    return buffer.count
}

// Creates or replaces a file with every chunk of `buffer`, in order, and returns the number of bytes written.
#[Swag.Discardable]
func writeAllBytes(fullName: string, buffer: ConcatBuffer)->u64 fail
{
    var stream = try openWrite(fullName)
    try stream.writeBuckets(ref buffer)
    try stream.closeChecked()
    return buffer.count()
}

// Creates or replaces a file with the spans in order, borrowing each span until the write returns.
func writeAllSpans(fullName: string, spans: [..] const ([..] const u8)) fail
{
    var stream = try openWrite(fullName)
    var batch: [WriteSpanBatchSize] WriteSpan
    var count  = 0_u64
    for bytes in spans where bytes.count
    {
        batch[count] = bytes
        count        += 1
        if count == batch.count
        {
            try stream.writeSpans(batch[until count])
            count = 0
        }
    }

    if count
    {
        try stream.writeSpans(batch[until count])
    }

    try stream.closeChecked()
}

// Creates or replaces a file with the UTF-8 bytes of `text` and returns the number of bytes written.
#[Swag.Discardable]
func writeAllText(fullName: string, text: string)->u64 fail => try writeAllBytes(fullName, cast([..] const u8, text))

// Encodes `text` as `encoding`, writes the resulting bytes, and returns their count.
//
// `includeBom` writes the encoding's byte-order mark when it has one. Validation and any
// transcoding finish before opening the destination, so an encoding error preserves the file.
#[Swag.Discardable]
func writeAllText(fullName: string, text: string, encoding: Text.Encoding, includeBom = false)->u64 fail
{
    if encoding == .Utf8
    {
        let body = cast([..] const u8, text)
        try Text.validateEncodeInput(body)
        if not includeBom
        {
            return try writeAllBytes(fullName, body)
        }

        let bom    = cast([..] const u8, Text.Utf8Bom)
        var stream = try openWrite(fullName)
        try stream.writePrefixed(bom, body)
        try stream.closeChecked()
        return bom.count + body.count
    }

    let bytes = try Text.encode(text, encoding, includeBom)
    return try writeAllBytes(fullName, bytes.toSlice())
}

// Creates or replaces a file with `lines`, each followed by `\n`, and returns the number of bytes written.
#[Swag.Discardable]
func writeAllLines(fullName: string, lines: Array!{string})->u64 fail
{
    var output = try ByteSink.createFile(fullName)
    for line in lines
    {
        try output.writeText(line)
        try output.writeByte('\n')
    }

    try output.close()
    return output.position()
}

// Copies the file `oldName` to `newName`, replacing the destination when it exists.
//
// The whole content is held in memory during the copy.
func duplicate(newName, oldName: string) fail
{
    let content = try readAllBytes(oldName)
    try writeAllBytes(newName, content.toSlice())
}
