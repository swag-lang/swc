#global private

using Core, Gui, Viewers

const LargeEntrySize = 2 * 1024 * 1024_u64

func writeVerificationFixture()->String
{
    var entries: [3] ZipFixtureEntry
    entries[0].name   = "a-large.bin"
    entries[0].method = 8
    entries[0].plain.resize(LargeEntrySize)
    for index in LargeEntrySize
    {
        entries[0].plain[index] = cast(u8, (index / 91) % 247)
    }

    var deflater: Compress.Deflate
    deflater.init(.BestSpeed, flags: .Zero)
    expect deflater.compress(ref entries[0].packed, entries[0].plain.toSlice())
    entries[1].name = "duplicate.txt"
    entries[2].name = "duplicate.txt"
    entries[1].plain.add("correct stored payload\n")
    entries[1].packed = entries[1].plain
    entries[2].plain.add("recorded stored payload\n")
    entries[2].packed    = entries[2].plain
    entries[2].packed[0] ^= 1
    let path    = Testing.tempFilePath("scope-zip-verification-", ".zip")
    let encoded = buildZipEntries(entries)
    discard expect File.writeAllBytes(path, encoded.toSlice())
    return path
}

// Duplicate paths still receive individual results, and verified metadata names the original bytes.
#test
{
    let path = writeVerificationFixture()
    defer discard catch File.delete(path)
    let archive = expect Archive.Zip.load(path)
    let report  = expect archive.verify(path)
    Swag.require(report.entries.count == 3 and report.verified == 2 and report.other == 1)
    Swag.require(report.entries[0].state == .Verified and report.entries[0].range.known)
    Swag.require(report.entries[0].range.offset == 30 + "a-large.bin".count)
    Swag.require(report.entries[0].range.length == archive.entries[0].compressedSize)
    for ref entry, index in archive.entries where entry.path == "duplicate.txt"
    {
        let result = ref report.entries[index]
        if entry.uncompressedSize == "correct stored payload\n".count
        {
            Swag.require(result.state == .Verified and result.range.known)
        }
        else
        {
            Swag.require(result.state == .Damaged and not result.range.known)
        }
    }

    let limited = expect archive.verify(path, maxWork: 64)
    Swag.require(limited.entries[0].state == .Limit)
    let encrypted   = scopeTestFixturePath("zip/zipcrypto-encrypted.zip")
    let protected   = expect Archive.Zip.load(encrypted)
    let unsupported = expect protected.verify(encrypted)
    Swag.require(unsupported.entries[0].state == .Unsupported)
}

// Cancelling from the first output callback stops a large Deflate entry while it is still decoding.
#test
{
    let path = writeVerificationFixture()
    defer discard catch File.delete(path)
    let archive = expect Archive.Zip.load(path)
    var pool:     Archive.PreviewPool
    var failure:  Swag.Error
    var observed: u64
    var calls:    u64
    var task:     Swag.Task
    task.submit(func|task = ref task, archive = ref archive, path = path.toString(), pool = ref pool, failure = ref failure, observed = ref observed, calls = ref calls|()
    {
        let progress = func|task, observed, calls|(count: u64)->bool
        {
            deref observed = count
            deref calls    += 1
            task.cancel()
            return true
        }

        discard catch archive.verify(path, pool, progress) into deref failure
    })
    task.wait()
    Swag.require(task.isCancelled() and failure.value() is File.SnapshotCopyCancelledError)
    Swag.require(calls == 1 and observed > 0 and observed < LargeEntrySize)
    discard expect pool.reserveListingWork(Archive.PreviewPool.workLimit())
    pool.releaseListingWork(Archive.PreviewPool.workLimit())
}

// Opening a ZIP normally shows Explorer. Its Lens command supplies results to the selected entry's information sheet.
#test
{
    let path = writeVerificationFixture()
    defer discard catch File.delete(path)
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, path, false)
    completeViewerWindowClassification(ref host, window)
    let explorer = unwrap window.explorer
    completeExplorer(ref host, explorer)
    Swag.require(window.isExploring() and explorer.listing.archive.hasZipDirectory)

    window.sendCommandEvent(ViewerCommands.TestArchive)
    explorer.verification.task.wait()
    host.pump()
    Swag.require(explorer.verificationReady and explorer.verification.report.verified == 2)
    var duplicates: u64
    for index, row in explorer.shown
    {
        let entry = ref explorer.entries[index]
        if entry.name != "duplicate.txt"
        {
            continue
        }

        explorer.grid.select(row)
        window.information.selectExplorer(explorer)
        let result   = ref window.information.archiveVerification
        let expected = entry.size == "correct stored payload\n".count ? Archive.VerificationState.Verified : .Damaged
        Swag.require(result.state == expected)
        Swag.require(result.range.known == (expected == .Verified))
        duplicates += 1
    }

    Swag.require(duplicates == 2)

    explorer.navigate(scopeTestFixturePath("zip/archive.zip"))
    Swag.require(explorer.archiveMemberVerification(0).state == .None)
    completeExplorer(ref host, explorer)
    Swag.require(not explorer.verificationReady)
}
