#global if #command == Swag.CompilerCommand.Test
#global private

// A snapshot releases its source, owns bounded-copy storage, and outlives its opener.
#test
{
    let fileName = CoreTests.makeFilesystemTestPath("core_mapped_snapshot.tmp")
    defer discard catch File.delete(fileName)
    var source: [130 * 1024] u8
    for ref value, index in source
    {
        deref value = cast(u8, (index % 251))
    }

    discard expect File.writeAllBytes(fileName, source)
    var mapped       = expect File.MappedFile.openSnapshot(fileName)
    let snapshotPath = mapped.temporary
    var region       = expect mapped.mapAll()
    mapped.close()
    discard expect File.writeAllText(fileName, "short")
    expect File.delete(fileName)
    Swag.require(Slice.equals(region.bytes(), source))
    region.close()
    Swag.require(not File.exists(snapshotPath))

    discard expect File.writeAllText(fileName, "")
    var empty       = expect File.MappedFile.openSnapshot(fileName)
    var emptyRegion = expect empty.mapAll()
    Swag.require(emptyRegion.isOpen() and not emptyRegion.bytes().count)

    discard expect File.writeAllBytes(fileName, source)
    const CopyBlock = 64 * 1024_u64
    for limit in [0_u64, 17, CopyBlock - 1, CopyBlock, CopyBlock + 1]
    {
        var prefix = expect File.MappedFile.openSnapshot(fileName, limit)
        Swag.require(expect prefix.size() == limit)
        var prefixRegion = expect prefix.mapAll()
        Swag.require(prefixRegion.isOpen())
        Swag.require(Slice.equals(prefixRegion.bytes(), source[until limit]))
    }

    let persisted = expect File.readAllBytes(fileName)
    Swag.require(Slice.equals(persisted.toSlice(), source))
}

// An observed copy reports real byte transfers and stops at the observer's request.
#test
{
    let fileName = CoreTests.makeFilesystemTestPath("core_mapped_snapshot_progress.tmp")
    defer discard catch File.delete(fileName)
    var source: Array!{u8}
    source.resize(2 * 1_048_576 + 32)
    source[0] = 19
    source[source.count - 1] = 71
    discard expect File.writeAllBytes(fileName, source.toSlice())

    let total   = source.count
    var transfers: Array!{u64}
    let observe = func|ref transfers, total|(completed, bytes: u64)->bool
    {
        Swag.require(bytes == total and completed <= bytes)
        transfers.add(completed)
        return true
    }

    var snapshot = expect File.MappedFile.openSnapshot(fileName, progress: observe)
    var region   = expect snapshot.mapAll()
    Swag.require(transfers.count >= 3 and transfers[0] == 0 and transfers.back() == total)
    for index in 1 until transfers.count
    {
        Swag.require(transfers[index] > transfers[index - 1])
    }

    Swag.require(Slice.equals(region.bytes(), source.toSlice()))

    var cancelledAt: u64
    let cancel = func|ref cancelledAt|(completed: u64, _: u64)->bool
    {
        cancelledAt = completed
        return completed == 0
    }

    var failure: Swag.Error
    discard catch File.MappedFile.openSnapshot(fileName, progress: cancel) into failure
    Swag.require(failure.value() is File.SnapshotCopyCancelledError)
    Swag.require(cancelledAt > 0 and cancelledAt < total)
    let original = expect File.readAllBytes(fileName)
    Swag.require(Slice.equals(original.toSlice(), source.toSlice()))
}

#test
{
    let fileName = CoreTests.makeFilesystemTestPath("core_mapped_file_shared.tmp")
    defer discard catch File.delete(fileName)

    var source: [96 * 1024] u8
    for ref value, index in source
    {
        deref value = cast(u8, (index % 251))
    }

    discard expect File.writeAllBytes(fileName, source)

    var mapped = expect File.MappedFile.open(fileName, .ReadWrite)
    Swag.require(expect mapped.size() == source.count)

    // The offset deliberately crosses the host allocation-granularity boundary so the public
    // slice starts after the internally aligned native view.
    var region   = expect mapped.map(64 * 1024 - 7, 32)
    let writable = region.writableBytes()
    writable[0]  = 0xA1
    writable[31] = 0xB2

    // A region owns the handles required by flush and remains usable after its source closes.
    mapped.close()
    Swag.require(region.bytes()[0] == 0xA1)
    expect region.flush()
    region.close()

    let persisted = expect File.readAllBytes(fileName)
    Swag.require(persisted[64 * 1024 - 7] == 0xA1)
    Swag.require(persisted[64 * 1024 - 7 + 31] == 0xB2)
}

#test
{
    let fileName = CoreTests.makeFilesystemTestPath("core_mapped_file_private.tmp")
    defer discard catch File.delete(fileName)

    let original: [8] u8 = [1, 2, 3, 4, 5, 6, 7, 8]
    discard expect File.writeAllBytes(fileName, original)

    var mapped = expect File.MappedFile.open(fileName, .CopyOnWrite)
    var region = expect mapped.mapAll()
    region.writableBytes()[3] = 99
    expect region.flush()
    Swag.require(region.bytes()[3] == 99)
    region.close()
    mapped.close()

    let persisted = expect File.readAllBytes(fileName)
    Swag.require(Slice.equals(persisted.toSlice(), original))
}

#test
{
    let fileName = CoreTests.makeFilesystemTestPath("core_mapped_file_empty_and_resize.tmp")
    defer discard catch File.delete(fileName)
    var stream = expect File.openWrite(fileName)
    stream.close()

    var mapped = expect File.MappedFile.open(fileName, .ReadWrite)
    var empty  = expect mapped.map(0, 0)
    Swag.require(empty.isOpen())
    Swag.require((empty.bytes()).count == 0)
    empty.close()
    Swag.require(not empty.isOpen())

    expect mapped.resize(8192)
    Swag.require(expect mapped.size() == 8192)
    var rangeErrorOutcome: Swag.Error
    discard catch mapped.map(8190, 4) into rangeErrorOutcome
    let rangeError = rangeErrorOutcome.value()
    Swag.require(rangeError != null)

    var region = expect mapped.map(4096, 4096)
    region.writableBytes()[0] = 42
    region.close()
    expect mapped.resize(16 * 1024)
    Swag.require(expect mapped.size() == 16 * 1024)
}

// Releasing the pages behind a walk is an accounting hint: the bytes read back unchanged, and
// an empty or unaligned range is accepted.
#test
{
    let fileName = CoreTests.makeFilesystemTestPath("core_mapped_file_release.tmp")
    defer discard catch File.delete(fileName)

    var source: [96 * 1024] u8
    for ref value, index in source
    {
        deref value = cast(u8, (index % 239))
    }

    discard expect File.writeAllBytes(fileName, source)

    var mapped = expect File.MappedFile.open(fileName)
    var region = expect mapped.mapAll()
    let bytes  = region.bytes()
    Swag.require(Slice.equals(bytes, source))

    File.MappedRegion.releasePages(bytes[0 until 0])
    File.MappedRegion.releasePages(bytes[1000 until 5000])
    File.MappedRegion.releasePages(bytes)
    Swag.require(Slice.equals(bytes, source))

    region.close()
    mapped.close()
}

// Closing a mapped file twice is safe, and its region remains valid until that region closes.
#test
{
    let fileName = CoreTests.makeFilesystemTestPath("core_mapped_file_close_lifetime.tmp")
    defer discard catch File.delete(fileName)

    let expected: [4] u8 = ['r'_u8, 'e'_u8, 'a'_u8, 'd'_u8]
    discard expect File.writeAllBytes(fileName, expected)

    var mapped = expect File.MappedFile.open(fileName)
    var region = expect mapped.mapAll()
    mapped.close()
    mapped.close()

    Swag.require(not mapped.isOpen())
    Swag.require(region.isOpen())
    Swag.require(Slice.equals(region.bytes(), expected))

    region.close()
    region.close()
    Swag.require(not region.isOpen())
}
