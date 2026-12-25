#global private

using Core

struct CryptoBatchTestError
{
    using base: Swag.BaseError
    marker:     u32
}

func raiseCryptoBatchTestError(marker: u32) fail
{
    fail CryptoBatchTestError{base: Swag.BaseError{Errors.mkString(Format.toString("batch failure %", marker))}, marker: marker}
}

// The first worker failure keeps its dynamic type and message after every producer catch ends.
#test
{
    var keys: Crypto.Keys
    var records, plain: Array!{u8}
    var batch = CryptoBatch{keys: ref keys, records: records.toSlice(), plain: plain.toSlice()}
    var task: Swag.Task
    task.submit(func|ref batch|()
    {
        scope
        {
            catch raiseCryptoBatchTestError(17) as e { batch.keepFirstError(e) }
        }

        scope
        {
            catch raiseCryptoBatchTestError(23) as e { batch.keepFirstError(e) }
        }
    })
    task.wait()

    var retained = batch.error
    batch.error.reset()
    var failureOutcome: Swag.Error
    catch retained.raise() into failureOutcome
    let failure = failureOutcome.value()
    Swag.require(failure is CryptoBatchTestError)
    if failure is CryptoBatchTestError as typed
    {
        Swag.require(typed.marker == 17)
        Swag.require(typed.message == "batch failure 17")
    }

    var emptyOutcome: Swag.Error
    catch batch.error.raise() into emptyOutcome
    let empty = emptyOutcome.value()
    Swag.require(empty == null)
}

func testPassword()->[..] const u8  => "correct horse battery staple"
func wrongPassword()->[..] const u8 => "wrong password"
func emptyBytes()->[..] const u8    => ""

func testContainerPath(tag: string)->String
{
    let temp = Env.getSpecialDirectory(.Temp)
    return Path.combine(temp, Format.toString("vault_%_%.bin", tag, Guid64.random()))
}

func rejectsPassword(path: string, password: [..] const u8)->bool
{
    var openErrorOutcome: Swag.Error
    discard catch Volume.open(path, password) into openErrorOutcome
    let openError = openErrorOutcome.value()
    return openError != null
}

func testDigestBytes(digest: Hash.Sha256.Digest)->[32] u8
{
    var result: #returntype
    for i in 8
    {
        let word = digest[i]
        result[i * 4 + 0] = cast(u8, ((word >> 24) & 0xFF))
        result[i * 4 + 1] = cast(u8, ((word >> 16) & 0xFF))
        result[i * 4 + 2] = cast(u8, ((word >> 8) & 0xFF))
        result[i * 4 + 3] = cast(u8, (word & 0xFF))
    }

    return result
}

func headerDigest(path: string, slot: u64)->[32] u8
{
    var file = expect File.open(path, .Open, .ReadWrite, .Read)
    defer file.close()
    var bytes: Array!{u8}
    bytes.resize(HeaderSlotSize)
    let readComplete = expect file.readExactAt(HeaderAreaOffset + slot * HeaderSlotSize, bytes.toSlice())
    Swag.require(readComplete)
    let result = testDigestBytes(Hash.Sha256.compute(bytes.toSlice()))
    Core.Crypto.secureClear(bytes.toSlice())
    return result
}

func flipByteAt(path: string, offset: u64)
{
    var file = expect File.open(path, .Open, .ReadWrite, .Read)
    defer file.close()
    var byte: [1] u8
    let readComplete = expect file.readExactAt(offset, byte)
    Swag.require(readComplete)
    byte[0] ^= 0x5A
    expect file.writeAllAt(offset, byte)
    expect file.flush()
}

// Copies a container its volume still holds open, which is how these tests stand in for a
// crash: the bytes on disk are whatever the last write left there. `File.duplicate` cannot do
// it, because it reads through a handle that shares reading alone and the live volume holds
// the file for writing.
func snapshotContainer(destination, source: string)
{
    var reader = expect File.open(source, .Open, .Read, .ReadWrite)
    defer reader.close()
    var bytes: Array!{u8}
    bytes.resize(expect reader.size())
    let readComplete = expect reader.readExactAt(0, bytes.toSlice())
    Swag.require(readComplete)
    expect File.writeAllBytes(destination, bytes.toSlice())
}

func flipHeaderByte(path: string, slot: u64)
{
    flipByteAt(path, HeaderAreaOffset + slot * HeaderSlotSize + HeaderRecordPrefixSize)
}

func secondPassword()->[..] const u8 => "a second way in entirely"
func thirdPassword()->[..] const u8  => "yet another passphrase!!"

// A container large enough to hold more metadata than one header slot can.
func pagingContainerSize()->u64 => DataOffset + 512 * BlockRecordSize

// A sequential file remains one mapping extent. In particular, changing only its name must fit
// the journal instead of checkpointing the complete node table again.
#test
{
    let path = testContainerPath("large-rename")
    defer discard catch File.delete(path)

    const DataBlockCount = 512_u64
    var volume = expect Volume.create(path, testPassword(), DataOffset + (DataBlockCount + 16) * BlockRecordSize)
    let fileId = expect volume.createNode("\\large.bin", false, FileAttributeNormal, emptyBytes())
    var source: Array!{u8}
    source.resize(DataBlockCount * BlockSize)
    for _, i in source
    {
        source[i] = cast(u8, ((i * 37 + 11) & 0xFF))
    }

    let bytesWritten = expect volume.writeNode(fileId, 0, source.toSlice(), false, false)
    Swag.require(bytesWritten == source.count)
    expect volume.commit()
    Swag.require(volume.nodeById(fileId)!.blocks.count == 1)
    Swag.require(volume.nodeById(fileId)!.blocks[0].count == DataBlockCount)

    let checkpoint = volume.checkpointAt
    let sequence   = volume.sequence
    expect volume.renameNode(fileId, "\\renamed.bin", false)
    Swag.require(volume.checkpointAt == checkpoint)
    Swag.require(volume.sequence == sequence + 1)
    volume.close()

    var reopened = expect Volume.open(path, testPassword())
    let node     = reopened.resolve("\\renamed.bin")
    Swag.require(node != null and node.blocks.count == 1)
    var first: [BlockSize] u8
    var last:  [BlockSize] u8
    let bytesRead = expect reopened.readNode(node.id, 0, first)
    Swag.require(bytesRead == BlockSize)
    let bytesRead2 = expect reopened.readNode(node.id, (DataBlockCount - 1) * BlockSize, last)
    Swag.require(bytesRead2 == BlockSize)
    Swag.require(Slice.equals(first, source[until BlockSize]))
    Swag.require(Slice.equals(last, source[(DataBlockCount - 1) * BlockSize until DataBlockCount * BlockSize]))
    reopened.close()
}

#test
{
    // A rename is namespace metadata, even when the file itself has enough disjoint runs to make
    // a full-node journal entry overflow. It must append one small record instead of checkpointing
    // the complete node table while Explorer waits under the namespace lock.
    let path = testContainerPath("fragmented-rename")
    defer discard catch File.delete(path)
    let salvaged = testContainerPath("fragmented-rename-salvaged")
    defer discard catch File.delete(salvaged)

    const RunCount = 180_u64
    var volume = expect Volume.create(path, testPassword(), pagingContainerSize())
    discard expect volume.createNode("\\destination", true, FileAttributeDirectory, emptyBytes())
    let fileId = expect volume.createNode("\\fragmented.bin", false, FileAttributeNormal, emptyBytes())
    var block: [BlockSize] u8 = [0x5A]
    for index in RunCount
    {
        let bytesWritten = expect volume.writeNode(fileId, index * 2 * BlockSize, block, false, false)
        Swag.require(bytesWritten == BlockSize)
    }

    expect volume.commit()
    Swag.require(volume.nodeById(fileId)!.blocks.count == RunCount)

    let checkpoint = volume.checkpointAt
    let sequence   = volume.sequence
    expect volume.renameNode(fileId, "\\destination\\moved.bin", false)
    Swag.require(volume.checkpointAt == checkpoint)
    Swag.require(volume.sequence == sequence + 1)

    // Copy the still-mounted image to model a process stopping before close consolidates it.
    snapshotContainer(salvaged, path)
    volume.close()

    var recovered = expect Volume.open(salvaged, testPassword())
    let moved     = recovered.resolve("\\destination\\moved.bin")
    Swag.require(moved != null and moved.blocks.count == RunCount)
    var readBack: [BlockSize] u8
    let bytesRead = expect recovered.readNode(moved.id, (RunCount - 1) * 2 * BlockSize, readBack)
    Swag.require(bytesRead == BlockSize)
    Swag.require(Slice.equals(block, readBack))
    recovered.close()
}

#test
{
    let path = testContainerPath("lifecycle")
    defer discard catch File.delete(path)

    let security: [6] u8 = [1, 4, 9, 16, 25, 36]
    var volume = expect Volume.create(path, testPassword(), MinimumSize)
    Swag.require(volume.containerSize == MinimumSize)
    Swag.require(volume.physicalSize > volume.containerSize)
    Swag.require(not (expect File.attributes(path)).has(.SparseFile))
    var storedLocator: [Crypto.RecordLocatorSize] u8
    let readComplete = expect volume.file.readExactAt(HeaderAreaOffset + volume.activeSlot * HeaderSlotSize, storedLocator)
    Swag.require(readComplete)
    var expectedLocator = expect Crypto.recordLocator(volume.keys.locator, HeaderLocatorKind, volume.activeSlot)
    Swag.require(Core.Crypto.constantTimeEqual(storedLocator[until HeaderLocatorCheckSize], expectedLocator[until HeaderLocatorCheckSize]))
    let encodedSize     = Crypto.load32(storedLocator[HeaderLocatorCheckSize until HeaderLocatorCheckSize + 4])
    let locatorMask     = Crypto.load32(expectedLocator[HeaderLocatorCheckSize until HeaderLocatorCheckSize + 4])
    let storedPlainSize = encodedSize ^ locatorMask
    Swag.require(storedPlainSize and storedPlainSize <= HeaderPlainSize)
    Core.Crypto.secureClear(expectedLocator)

    let root = volume.resolve("\\")
    Swag.require(root != null)
    Swag.require(root.creationTime != 0)
    let rootTimestamp = Time.Timestamp.fromTicks(root.creationTime + VolumeTimestampEpoch)
    Swag.require(rootTimestamp.toDateTime().isValid())

    let directoryId = expect volume.createNode("\\documents", true, FileAttributeDirectory, emptyBytes())
    let fileId      = expect volume.createNode("\\documents\\sample.bin", false, FileAttributeNormal, security)
    Swag.require(directoryId != fileId)
    Swag.require(volume.resolve("\\DOCUMENTS\\SAMPLE.BIN") != null)

    var source: [7000] u8
    for _, i in source
    {
        source[i] = cast(u8, ((i * 37 + 11) & 0xFF))
    }

    let bytesWritten = expect volume.writeNode(fileId, 0, source, false, false)
    Swag.require(bytesWritten == #sizeof(source))
    expect volume.commit()

    var readBack: [7000] u8
    let bytesRead = expect volume.readNode(fileId, 0, readBack)
    Swag.require(bytesRead == #sizeof(readBack))
    Swag.require(Slice.equals(source, readBack))
    var beyondEnd: [16] u8
    let bytesRead2 = expect volume.readNode(fileId, #sizeof(source), beyondEnd)
    Swag.require(bytesRead2 == 0)

    expect volume.renameNode(fileId, "\\documents\\renamed.bin", false)
    Swag.require(volume.resolve("\\documents\\sample.bin") == null)
    Swag.require(volume.resolve("\\documents\\renamed.bin") != null)
    let physicalSize = volume.physicalSize
    volume.close()

    var raw = expect File.open(path, .Open, .ReadWrite, .Read)
    Swag.require(expect raw.size() == physicalSize)
    raw.close()

    let beforeFirst  = headerDigest(path, 0)
    let beforeSecond = headerDigest(path, 1)
    Swag.require(rejectsPassword(path, wrongPassword()))
    let afterFirst  = headerDigest(path, 0)
    let afterSecond = headerDigest(path, 1)
    Swag.require(Slice.equals(beforeFirst, afterFirst))
    Swag.require(Slice.equals(beforeSecond, afterSecond))

    var reopened = expect Volume.open(path, testPassword())
    let node     = reopened.resolve("\\documents\\renamed.bin")
    Swag.require(node != null)
    Swag.require(node.size == #sizeof(source))
    Swag.require(Slice.equals(node.security.toSlice(), security))
    var reopenedData: [7000] u8
    let bytesRead3 = expect reopened.readNode(node.id, 0, reopenedData)
    Swag.require(bytesRead3 == #sizeof(reopenedData))
    Swag.require(Slice.equals(source, reopenedData))
    expect reopened.deleteNode(node.id)
    expect reopened.deleteNode(directoryId)
    reopened.close()

    var finalOpen = expect Volume.open(path, testPassword())
    Swag.require(finalOpen.resolve("\\documents") == null)
    finalOpen.close()
}

#test
{
    let path = testContainerPath("sparse")
    defer discard catch File.delete(path)

    var volume       = expect Volume.create(path, testPassword(), MinimumSize)
    let fileId       = expect volume.createNode("\\sparse.bin", false, FileAttributeNormal, emptyBytes())
    let freeBaseline = volume.freeBlockCount()

    let first: [3] u8 = [1, 2, 3]
    let bytesWritten  = expect volume.writeNode(fileId, 10, first, false, false)
    Swag.require(bytesWritten == 3)
    expect volume.resizeNode(fileId, 2 * BlockSize + 5)

    let appended: [3] u8 = [9, 8, 7]
    let bytesWritten2    = expect volume.writeNode(fileId, 0, appended, true, false)
    Swag.require(bytesWritten2 == 3)
    let sizeBeforeConstraint = volume.nodeById(fileId)!.size
    let constrained: [4] u8  = [4, 5, 6, 7]
    let bytesWritten3        = expect volume.writeNode(fileId, sizeBeforeConstraint - 2, constrained, false, true)
    Swag.require(bytesWritten3 == 2)
    Swag.require(volume.nodeById(fileId)!.size == sizeBeforeConstraint)

    var hole: [32] u8
    let bytesRead = expect volume.readNode(fileId, BlockSize, hole)
    Swag.require(bytesRead == #sizeof(hole))
    for byte in hole
    {
        Swag.require(byte == 0)
    }

    var tail: [4] u8
    let bytesRead2 = expect volume.readNode(fileId, sizeBeforeConstraint - 4, tail)
    Swag.require(bytesRead2 == 4)
    Swag.require(tail[0] == 0 and tail[1] == 9 and tail[2] == 4 and tail[3] == 5)

    expect volume.resizeNode(fileId, 12)
    expect volume.resizeNode(fileId, 20)
    expect volume.commit()
    Swag.require(volume.freeBlockCount() == freeBaseline - 1)

    var grown: [20] u8
    let bytesRead3 = expect volume.readNode(fileId, 0, grown)
    Swag.require(bytesRead3 == #sizeof(grown))
    for i in 10
    {
        Swag.require(grown[i] == 0)
    }

    Swag.require(grown[10] == 1 and grown[11] == 2)
    for i in 12 until 20
    {
        Swag.require(grown[i] == 0)
    }

    volume.close()
    var reopened     = expect Volume.open(path, testPassword())
    let reopenedNode = unwrap reopened.resolve("\\sparse.bin")
    Swag.require(reopenedNode.size == 20)
    var persisted: [20] u8
    let bytesRead4 = expect reopened.readNode(reopenedNode.id, 0, persisted)
    Swag.require(bytesRead4 == #sizeof(persisted))
    Swag.require(Slice.equals(grown, persisted))
    expect reopened.deleteNode(reopenedNode.id)
    Swag.require(reopened.freeBlockCount() == freeBaseline)
    reopened.close()
}

#test
{
    let path = testContainerPath("errors")
    defer discard catch File.delete(path)

    var volume     = expect Volume.create(path, testPassword(), MinimumSize)
    let folderId   = expect volume.createNode("\\folder", true, FileAttributeDirectory, emptyBytes())
    let nestedId   = expect volume.createNode("\\folder\\nested", true, FileAttributeDirectory, emptyBytes())
    let readOnlyId = expect volume.createNode("\\readonly.bin", false, FileAttributeReadOnly, emptyBytes())

    var duplicateErrorOutcome: Swag.Error
    discard catch volume.createNode("\\FOLDER", true, 0, emptyBytes()) into duplicateErrorOutcome
    let duplicateError = duplicateErrorOutcome.value()
    Swag.require(duplicateError != null)
    var parentErrorOutcome: Swag.Error
    discard catch volume.createNode("\\missing\\file", false, 0, emptyBytes()) into parentErrorOutcome
    let parentError = parentErrorOutcome.value()
    Swag.require(parentError != null)
    var nameErrorOutcome: Swag.Error
    discard catch volume.createNode("\\.", false, 0, emptyBytes()) into nameErrorOutcome
    let nameError = nameErrorOutcome.value()
    Swag.require(nameError != null)
    var notDirectoryErrorOutcome: Swag.Error
    discard catch volume.createNode("\\readonly.bin\\child", false, 0, emptyBytes()) into notDirectoryErrorOutcome
    let notDirectoryError = notDirectoryErrorOutcome.value()
    Swag.require(notDirectoryError != null)

    let data:   [1] u8 = [7]
    var output: [1] u8
    var readOnlyErrorOutcome: Swag.Error
    discard catch volume.writeNode(readOnlyId, 0, data, false, false) into readOnlyErrorOutcome
    let readOnlyError = readOnlyErrorOutcome.value()
    Swag.require(readOnlyError != null)
    var readDirectoryErrorOutcome: Swag.Error
    discard catch volume.readNode(folderId, 0, output) into readDirectoryErrorOutcome
    let readDirectoryError = readDirectoryErrorOutcome.value()
    Swag.require(readDirectoryError != null)
    var writeDirectoryErrorOutcome: Swag.Error
    discard catch volume.writeNode(folderId, 0, data, false, false) into writeDirectoryErrorOutcome
    let writeDirectoryError = writeDirectoryErrorOutcome.value()
    Swag.require(writeDirectoryError != null)
    var resizeDirectoryErrorOutcome: Swag.Error
    discard catch volume.resizeNode(folderId, 1) into resizeDirectoryErrorOutcome
    let resizeDirectoryError = resizeDirectoryErrorOutcome.value()
    Swag.require(resizeDirectoryError != null)
    var nonEmptyErrorOutcome: Swag.Error
    discard catch volume.deleteNode(folderId) into nonEmptyErrorOutcome
    let nonEmptyError = nonEmptyErrorOutcome.value()
    Swag.require(nonEmptyError != null)
    var rootDeleteErrorOutcome: Swag.Error
    discard catch volume.deleteNode(1) into rootDeleteErrorOutcome
    let rootDeleteError = rootDeleteErrorOutcome.value()
    Swag.require(rootDeleteError != null)
    var rootRenameErrorOutcome: Swag.Error
    discard catch volume.renameNode(1, "\\root", false) into rootRenameErrorOutcome
    let rootRenameError = rootRenameErrorOutcome.value()
    Swag.require(rootRenameError != null)
    var cycleErrorOutcome: Swag.Error
    discard catch volume.renameNode(folderId, "\\folder\\nested\\moved", false) into cycleErrorOutcome
    let cycleError = cycleErrorOutcome.value()
    Swag.require(cycleError != null)

    let firstId  = expect volume.createNode("\\first.bin", false, 0, emptyBytes())
    let secondId = expect volume.createNode("\\second.bin", false, 0, emptyBytes())
    var collisionErrorOutcome: Swag.Error
    discard catch volume.renameNode(firstId, "\\second.bin", false) into collisionErrorOutcome
    let collisionError = collisionErrorOutcome.value()
    Swag.require(collisionError != null)
    expect volume.renameNode(firstId, "\\second.bin", true)
    Swag.require(volume.nodeById(secondId) == null)
    Swag.require(volume.resolve("\\second.bin")!.id == firstId)
    var typeErrorOutcome: Swag.Error
    discard catch volume.renameNode(firstId, "\\folder", true) into typeErrorOutcome
    let typeError = typeErrorOutcome.value()
    Swag.require(typeError != null)

    expect volume.deleteNode(nestedId)
    expect volume.deleteNode(folderId)
    expect volume.deleteNode(readOnlyId)
    expect volume.deleteNode(firstId)
    volume.close()
}

// A verbatim `\\?\` path reaches the volume with the '/' separators its caller wrote. They must
// split exactly like '\\', or the entry lands under the root with a name Windows cannot open.
#test
{
    let path = testContainerPath("slashes")
    defer discard catch File.delete(path)

    var volume   = expect Volume.create(path, testPassword(), MinimumSize)
    let folderId = expect volume.createNode("\\folder", true, FileAttributeDirectory, emptyBytes())
    let fileId   = expect volume.createNode("\\folder/file.bin", false, FileAttributeNormal, emptyBytes())
    Swag.require(volume.nodeById(fileId)!.parentId == folderId)
    Swag.require(volume.nodeById(fileId)!.name == "file.bin")
    Swag.require(volume.resolve("\\folder\\file.bin")!.id == fileId)
    Swag.require(volume.resolve("/folder/file.bin")!.id == fileId)
    Swag.require(volume.resolve("\\folder/file.bin")!.id == fileId)

    let nestedId = expect volume.createNode("/folder/nested", true, FileAttributeDirectory, emptyBytes())
    expect volume.renameNode(fileId, "\\folder/nested/moved.bin", false)
    Swag.require(volume.nodeById(fileId)!.parentId == nestedId)
    Swag.require(volume.nodeById(fileId)!.name == "moved.bin")
    Swag.require(volume.resolve("\\folder\\nested\\moved.bin")!.id == fileId)
    Swag.require(volume.resolve("\\folder\\file.bin") == null)
    volume.close()
}

#test
{
    let path = testContainerPath("validation")
    defer discard catch File.delete(path)

    var sizeErrorOutcome: Swag.Error
    var smallAttempt:     #decltype(expect Volume.create(path, testPassword(), MinimumSize - 1))
    catch { smallAttempt = try Volume.create(path, testPassword(), MinimumSize - 1) } into sizeErrorOutcome
    let sizeError = sizeErrorOutcome.value()
    smallAttempt.close()
    Swag.require(sizeError != null)
    Swag.require(not File.exists(path))

    var original = expect Volume.create(path, testPassword(), MinimumSize)
    original.close()
    var duplicateErrorOutcome: Swag.Error
    var duplicate: #decltype(expect Volume.create(path, testPassword(), MinimumSize))
    catch { duplicate = try Volume.create(path, testPassword(), MinimumSize) } into duplicateErrorOutcome
    let duplicateError = duplicateErrorOutcome.value()
    duplicate.close()
    Swag.require(duplicateError != null)
    Swag.require(File.exists(path))

    var openEmptyErrorOutcome: Swag.Error
    discard catch Volume.open(path, emptyBytes()) into openEmptyErrorOutcome
    let openEmptyError = openEmptyErrorOutcome.value()
    Swag.require(openEmptyError != null)
    let missingPath = testContainerPath("missing")
    var missingErrorOutcome: Swag.Error
    discard catch Volume.open(missingPath, testPassword()) into missingErrorOutcome
    let missingError = missingErrorOutcome.value()
    Swag.require(missingError != null)

    var reopened = expect Volume.open(path, testPassword())
    reopened.close()

    let shortPath = testContainerPath("short")
    defer discard catch File.delete(shortPath)
    var shortFile = expect File.open(shortPath, .CreateNew, .ReadWrite, .Read)
    expect shortFile.resize(128)
    shortFile.close()
    Swag.require(rejectsPassword(shortPath, testPassword()))
}

#test
{
    let path = testContainerPath("headers")
    defer discard catch File.delete(path)

    var volume = expect Volume.create(path, testPassword(), MinimumSize)
    discard expect volume.createNode("\\latest", true, FileAttributeDirectory, emptyBytes())
    volume.close()
    let activeSlot = cast(u64, volume.activeSlot)

    // The damaged slot falls back to the other checkpoint, and the journal
    // records written after that checkpoint bring the volume back up to date.
    flipHeaderByte(path, activeSlot)
    var fallback = expect Volume.open(path, testPassword())
    Swag.require(fallback.resolve("\\latest") != null)
    fallback.close()

    // Recovering consolidated what the journal held into the slot that was damaged, so the
    // container came out of that session whole again. Only damaging both slots leaves it with
    // no checkpoint to fall back to.
    flipHeaderByte(path, activeSlot)
    flipHeaderByte(path, 1 - activeSlot)
    Swag.require(rejectsPassword(path, testPassword()))
}

#test
{
    // A change is one small journal record, not a rewrite of the whole metadata
    // image, and an unmount consolidates the journal into a checkpoint.
    let path = testContainerPath("journal")
    defer discard catch File.delete(path)

    var volume      = expect Volume.create(path, testPassword(), MinimumSize)
    let afterCreate = volume.sequence
    Swag.require(volume.checkpointAt == afterCreate)

    discard expect volume.createNode("\\one", true, FileAttributeDirectory, emptyBytes())
    discard expect volume.createNode("\\two", true, FileAttributeDirectory, emptyBytes())
    Swag.require(volume.sequence == afterCreate + 2)
    Swag.require(volume.checkpointAt == afterCreate)

    // Filling the journal forces a checkpoint rather than overwriting a record
    // that has not been consolidated yet.
    for i in JournalCapacity
    {
        discard expect volume.createNode(Format.toString("\\filler_%", i), true, FileAttributeDirectory, emptyBytes())
    }

    Swag.require(volume.checkpointAt > afterCreate)
    Swag.require(volume.sequence - volume.checkpointAt < JournalCapacity)
    volume.close()

    var reopened = expect Volume.open(path, testPassword())
    Swag.require(reopened.resolve("\\one") != null)
    Swag.require(reopened.resolve("\\two") != null)
    for i in JournalCapacity
    {
        Swag.require(reopened.resolve(Format.toString("\\filler_%", i)) != null)
    }

    // Closing consolidated everything, so nothing is left to replay.
    Swag.require(reopened.sequence == reopened.checkpointAt)
    Swag.require(reopened.journalRecordsRead == 1)
    reopened.close()
}

#test
{
    // What a crash would leave on disk is exactly the file as it stands between
    // operations, so copying it there and opening the copy is a faithful
    // power-loss test. The journal is what makes those changes survive without
    // a checkpoint having been written.
    let path = testContainerPath("crash")
    defer discard catch File.delete(path)
    let salvaged = testContainerPath("crash_salvaged")
    defer discard catch File.delete(salvaged)

    var volume = expect Volume.create(path, testPassword(), MinimumSize)
    let checkpointBefore = volume.checkpointAt

    let fileId           = expect volume.createNode("\\survivor.bin", false, FileAttributeNormal, emptyBytes())
    let payload: [40] u8 = [3]
    let bytesWritten     = expect volume.writeNode(fileId, 0, payload, false, false)
    Swag.require(bytesWritten == #sizeof(payload))
    expect volume.commit()
    discard expect volume.createNode("\\also_here", true, FileAttributeDirectory, emptyBytes())

    // No checkpoint has happened since creation: everything above lives only in
    // the journal.
    Swag.require(volume.checkpointAt == checkpointBefore)
    Swag.require(volume.sequence > checkpointBefore)
    snapshotContainer(salvaged, path)
    volume.close()

    var recovered = expect Volume.open(salvaged, testPassword())
    let node      = recovered.resolve("\\survivor.bin")
    Swag.require(node != null)
    Swag.require(node.size == #sizeof(payload))
    var readBack: [40] u8
    let bytesRead = expect recovered.readNode(node.id, 0, readBack)
    Swag.require(bytesRead == #sizeof(readBack))
    Swag.require(Slice.equals(payload, readBack))
    Swag.require(recovered.resolve("\\also_here") != null)
    Swag.require(recovered.journalRecordsRead == recovered.sequence - recovered.checkpointAt + 1)
    recovered.close()

    // The salvaged container is now consolidated and still opens normally.
    var again = expect Volume.open(salvaged, testPassword())
    Swag.require(again.sequence == again.checkpointAt)
    Swag.require(again.resolve("\\survivor.bin") != null)
    again.close()
}

#test
{
    // A journal record that was torn stops the replay: everything after it
    // belongs to an operation that never completed.
    let path = testContainerPath("torn")
    defer discard catch File.delete(path)

    var volume        = expect Volume.create(path, testPassword(), MinimumSize)
    let firstSequence = volume.sequence + 1
    discard expect volume.createNode("\\first", true, FileAttributeDirectory, emptyBytes())
    discard expect volume.createNode("\\second", true, FileAttributeDirectory, emptyBytes())
    let salvaged = testContainerPath("torn_salvaged")
    defer discard catch File.delete(salvaged)
    snapshotContainer(salvaged, path)
    volume.close()

    // Damage the first record. The second one is intact but unreachable, because
    // replay may not skip a missing sequence.
    flipByteAt(salvaged, JournalAreaOffset + (firstSequence % JournalCapacity) * JournalRecordSize + HeaderRecordPrefixSize)

    var recovered = expect Volume.open(salvaged, testPassword())
    Swag.require(recovered.resolve("\\first") == null)
    Swag.require(recovered.resolve("\\second") == null)
    Swag.require(recovered.journalRecordsRead == 1)
    recovered.close()
}

#test
{
    // A journal sequence belongs to exactly one circular slot. Even an authentic record in a
    // different slot is not the next durable operation and must not be searched for elsewhere.
    let path = testContainerPath("misplaced_journal")
    defer discard catch File.delete(path)

    var volume    = expect Volume.create(path, testPassword(), MinimumSize)
    let expected  = volume.checkpointAt + 1
    let wrongSlot = (expected + 1) % JournalCapacity
    var removed:  Array!{u64}
    var upserted: Array!{*Node}
    var metadata: Array!{*Node}
    let plain     = JournalRecord.encode(expected, volume.nextNodeId, volume.label, removed.toSlice(), upserted.toSlice(), metadata.toSlice())
    expect volume.writeFramedRecord(JournalAreaOffset + wrongSlot * JournalRecordSize, JournalRecordSize, JournalLocatorKind, JournalKind, wrongSlot, plain.toSlice())
    volume.close()

    var reopened = expect Volume.open(path, testPassword())
    Swag.require(reopened.sequence == reopened.checkpointAt)
    Swag.require(reopened.journalRecordsRead == 1)
    reopened.close()
}

#test
{
    // Advancing a sequence is part of every durable change. A header at the integer limit cannot
    // wrap back to zero and make a later record look older than the container.
    let path = testContainerPath("maximum_sequence")
    defer discard catch File.delete(path)

    var volume = expect Volume.create(path, testPassword(), MinimumSize)
    volume.sequence     = Swag.U64.Max
    volume.checkpointAt = Swag.U64.Max
    var plain = expect volume.serializeHeader()
    expect volume.writeFramedRecord(HeaderAreaOffset + cast(u64, volume.activeSlot) * HeaderSlotSize, HeaderSlotSize, HeaderLocatorKind, HeaderKind, volume.activeSlot, plain.toSlice())
    volume.dirty = false
    volume.close()

    Swag.require(rejectsPassword(path, testPassword()))
}

#test
{
    // A container may now hold far more metadata than one header slot, because
    // the node table lives in encrypted blocks and the header only indexes them.
    let path = testContainerPath("paging")
    defer discard catch File.delete(path)

    // Use the variable-length metadata field to cross the header boundary with a few nodes.
    const FileCount = HeaderPlainSize / BlockSize + 1
    let security: [BlockSize] u8 = [0x5A]

    var volume = expect Volume.create(path, testPassword(), MinimumSize)
    for i in FileCount
    {
        discard expect volume.createNodePending(Format.toString("\\entry_%.bin", i), false, FileAttributeNormal, security)
    }

    expect volume.commit()
    volume.close()

    Swag.require(volume.metadataSize > HeaderPlainSize)
    Swag.require(volume.metadataPages.count > 1)

    var reopened = expect Volume.open(path, testPassword())
    Swag.require(reopened.nodes.count == FileCount + 1)
    for i in FileCount
    {
        let node = unwrap reopened.resolve(Format.toString("\\entry_%.bin", i))
        Swag.require(Slice.equals(node.security.toSlice(), security))
    }

    // Deleting everything gives the metadata pages back too.
    for i in FileCount
    {
        let node = unwrap reopened.resolve(Format.toString("\\entry_%.bin", i))
        expect reopened.deleteNode(node.id)
    }

    reopened.close()

    var emptied = expect Volume.open(path, testPassword())
    Swag.require(emptied.nodes.count == 1)
    Swag.require(emptied.metadataPages.count == 1)
    emptied.close()
}

#test
{
    // A password only ever unwraps the master key, so changing one rotates key slots and leaves
    // every encrypted block alone. The replacement is verified before the old slot is erased.
    let path = testContainerPath("keyslots")
    defer discard catch File.delete(path)

    let payload: [64] u8 = [7]
    var volume           = expect Volume.create(path, testPassword(), MinimumSize)
    let fileId           = expect volume.createNode("\\secret.bin", false, FileAttributeNormal, emptyBytes())
    let bytesWritten     = expect volume.writeNode(fileId, 0, payload, false, false)
    Swag.require(bytesWritten == #sizeof(payload))
    Swag.require(volume.keySlotCount() == 1)

    expect volume.changePassword(testPassword(), secondPassword())
    Swag.require(volume.keySlotCount() == 1)
    volume.close()

    Swag.require(rejectsPassword(path, testPassword()))
    var reopened  = expect Volume.open(path, secondPassword())
    var readBack: [64] u8
    let node      = unwrap reopened.resolve("\\secret.bin")
    let bytesRead = expect reopened.readNode(node.id, 0, readBack)
    Swag.require(bytesRead == #sizeof(readBack))
    Swag.require(Slice.equals(payload, readBack))

    // A second password opens the same container, and removing one leaves the
    // other working.
    discard expect reopened.addPassword(thirdPassword())
    Swag.require(reopened.keySlotCount() == 2)
    reopened.close()

    var viaThird = expect Volume.open(path, thirdPassword())
    Swag.require(viaThird.keySlotCount() == 2)
    Swag.require(viaThird.resolve("\\secret.bin") != null)

    var sameSlotErrorOutcome: Swag.Error
    discard catch viaThird.removePassword(thirdPassword(), thirdPassword()) into sameSlotErrorOutcome
    let sameSlotError = sameSlotErrorOutcome.value()
    Swag.require(sameSlotError != null)
    switch sameSlotError
    {
    case Swagvault.Error as volumeError: Swag.require(volumeError.kind == .AccessDenied)
    default: Swag.require(false)
    }

    expect viaThird.removePassword(secondPassword(), thirdPassword())
    Swag.require(viaThird.keySlotCount() == 1)
    viaThird.close()

    Swag.require(rejectsPassword(path, secondPassword()))
    var last = expect Volume.open(path, thirdPassword())
    Swag.require(last.resolve("\\secret.bin") != null)

    // The last remaining password cannot be removed: a container no password
    // opens is unrecoverable.
    var lastErrorOutcome: Swag.Error
    discard catch last.removePassword(thirdPassword(), secondPassword()) into lastErrorOutcome
    let lastError = lastErrorOutcome.value()
    Swag.require(lastError != null)

    var duplicateErrorOutcome: Swag.Error
    discard catch last.addPassword(thirdPassword()) into duplicateErrorOutcome
    let duplicateError = duplicateErrorOutcome.value()
    Swag.require(duplicateError != null)
    var wrongCurrentErrorOutcome: Swag.Error
    discard catch last.changePassword(secondPassword(), testPassword()) into wrongCurrentErrorOutcome
    let wrongCurrentError = wrongCurrentErrorOutcome.value()
    Swag.require(wrongCurrentError != null)
    last.close()
}

#test
{
    // A bit reserved by an interrupted password add cannot keep the current valid password from
    // being the last usable way into the container.
    let path = testContainerPath("reservedslot")
    defer discard catch File.delete(path)

    var volume        = expect Volume.create(path, testPassword(), MinimumSize)
    var reservedIndex = 0_u64
    while (volume.keySlotMask & keySlotBit(reservedIndex)) != 0
    {
        reservedIndex += 1
    }

    volume.keySlotMask |= keySlotBit(reservedIndex)
    volume.touchScalars()
    expect volume.checkpoint()
    volume.close()

    var reopened = expect Volume.open(path, testPassword())
    var error: Swag.Error
    catch reopened.removePassword(testPassword(), secondPassword()) into error
    let removalError = error.value()
    Swag.require(removalError != null)
    switch removalError
    {
    case Swagvault.Error as volumeError: Swag.require(volumeError.kind == .AccessDenied)
    default: Swag.require(false)
    }

    reopened.close()

    var stillOpen = expect Volume.open(path, testPassword())
    Swag.require(stillOpen.keySlotCount() == 2)
    stillOpen.close()
}

#test
{
    // Every key slot is uniformly distributed, so the slot area never says how
    // many passwords a container has.
    let path = testContainerPath("slotnoise")
    defer discard catch File.delete(path)

    Swag.require(keySlotIndex(0) == 0)
    Swag.require(keySlotIndex(1) == 1)
    Swag.require(keySlotIndex(2) == 2)
    Swag.require(keySlotIndex(3) == 3)

    var volume      = expect Volume.create(path, testPassword(), MinimumSize)
    let initialMask = volume.keySlotMask
    Swag.require(initialMask != 0 and (initialMask & (initialMask - 1)) == 0)
    volume.close()

    var file         = expect File.open(path, .Open, .ReadWrite, .Read)
    var area: [KeySlotAreaSize] u8
    let readComplete = expect file.readExactAt(KeySlotAreaOffset, area)
    Swag.require(readComplete)
    file.close()

    // A used slot and an unused one are both noise: no run of repeated bytes
    // marks the boundary between them.
    var runs = 0_u64
    for i in KeySlotAreaSize - 1
    {
        if area[i] == area[i + 1]
        {
            runs += 1
        }
    }

    Swag.require(runs < KeySlotAreaSize / 8)

    // Damaging the only slot makes the container unopenable, which is what shows
    // the master key really is wrapped there and nowhere else.
    var occupiedIndex = 0_u64
    while (initialMask & keySlotBit(occupiedIndex)) == 0
    {
        occupiedIndex += 1
    }

    flipByteAt(path, keySlotPayloadOffset(occupiedIndex))
    Swag.require(rejectsPassword(path, testPassword()))
}

#test
{
    // Creation reports how far the randomization has come, and reaches the end of it.
    let path = testContainerPath("progress")
    defer discard catch File.delete(path)

    var progress: VolumeProgress
    Swag.require(progress.counts().ratio() == 0)
    Swag.require(not progress.isCanceled())

    var volume = expect Volume.create(path, testPassword(), MinimumSize, ref progress)
    volume.close()
    Swag.require(progress.counts().ratio() == 1)
}

#test
{
    // A creation the caller stops fails with `Canceled` and leaves nothing behind, exactly
    // like every other failure of `create`.
    let path = testContainerPath("cancel")
    defer discard catch File.delete(path)

    var progress: VolumeProgress
    progress.cancel()
    Swag.require(progress.isCanceled())

    var cancelErrorOutcome: Swag.Error
    var stopped: #decltype(expect Volume.create(path, testPassword(), MinimumSize, ref progress))
    catch { stopped = try Volume.create(path, testPassword(), MinimumSize, ref progress) } into cancelErrorOutcome
    let cancelError = cancelErrorOutcome.value()
    stopped.close()
    Swag.require(cancelError != null)
    Swag.require(assume cast(Swagvault.Error, cancelError).kind == .Canceled)
    Swag.require(not File.exists(path))

    // Arming the tracker for the next operation clears the cancellation the stopped one left.
    progress.begin(0)
    Swag.require(not progress.isCanceled())

    var created = expect Volume.create(path, testPassword(), MinimumSize, ref progress)
    created.close()
    Swag.require(File.exists(path))
}

#test
{
    // The fill is what hides which blocks of a container hold data, so it has to look like
    // noise everywhere, including across the chunk boundary the fill loop writes on.
    let path = testContainerPath("fillnoise")
    defer discard catch File.delete(path)

    let size = 2_u64 * 1024 * 1024
    Swag.require(size > MinimumSize)
    var volume = expect Volume.create(path, testPassword(), size)
    volume.close()

    // A window that straddles the chunk boundary, taken past every structure the container
    // writes, so what it reads is fill and nothing else.
    var file = expect File.open(path, .Open, .ReadWrite, .Read)
    defer file.close()
    var window: [8192] u8
    let readComplete = expect file.readExactAt(RandomizeChunkSize - 4096, window)
    Swag.require(readComplete)

    var runs = 0_u64
    var counts: [256] u64
    for byte, i in window
    {
        counts[byte] += 1
        if i and window[i - 1] == byte
        {
            runs += 1
        }
    }

    Swag.require(runs < window.count / 8)
    for count in counts
    {
        Swag.require(count > 0)
    }
}

#test
{
    // A container with no password is a container whose key slot the empty password opens.
    // Everything else about it is unchanged: the blocks are encrypted under the same kind of
    // master key, and it reports nothing about itself that a protected one would not.
    let path = testContainerPath("nopassword")
    defer discard catch File.delete(path)

    let payload: [32] u8 = [3]
    var volume           = expect Volume.create(path, emptyBytes(), MinimumSize)
    let fileId           = expect volume.createNode("\\open.bin", false, FileAttributeNormal, emptyBytes())
    let bytesWritten     = expect volume.writeNode(fileId, 0, payload, false, false)
    Swag.require(bytesWritten == #sizeof(payload))
    Swag.require(volume.keySlotCount() == 1)
    volume.close()

    // It opens without one, and refuses a password all the same: an unprotected container is
    // not one that takes anything.
    Swag.require(rejectsPassword(path, testPassword()))
    var reopened  = expect Volume.open(path, emptyBytes())
    var readBack: [32] u8
    let node      = unwrap reopened.resolve("\\open.bin")
    let bytesRead = expect reopened.readNode(node.id, 0, readBack)
    Swag.require(bytesRead == #sizeof(readBack))
    Swag.require(Slice.equals(payload, readBack))

    // Protecting it afterwards is one key-slot write, and it reads back exactly the same.
    expect reopened.changePassword(emptyBytes(), testPassword())
    reopened.close()

    Swag.require(rejectsPassword(path, emptyBytes()))
    var protected = expect Volume.open(path, testPassword())
    Swag.require(protected.resolve("\\open.bin") != null)

    // A second way in still has to be a password: an unprotected slot beside a protected one
    // would undo the protection without saying so.
    var emptyAddErrorOutcome: Swag.Error
    discard catch protected.addPassword(emptyBytes()) into emptyAddErrorOutcome
    let emptyAddError = emptyAddErrorOutcome.value()
    Swag.require(emptyAddError != null)

    // Taking the protection back off is the same call the other way round.
    expect protected.changePassword(testPassword(), emptyBytes())
    protected.close()

    Swag.require(rejectsPassword(path, testPassword()))
    var open = expect Volume.open(path, emptyBytes())
    Swag.require(open.resolve("\\open.bin") != null)
    open.close()
}

#test
{
    // Growing extends the file, randomizes what it added, and publishes the new geometry in
    // one checkpoint. Everything the container held is where it was.
    let path = testContainerPath("grow")
    defer discard catch File.delete(path)

    let payload: [64] u8 = [9]
    var volume           = expect Volume.create(path, testPassword(), MinimumSize)
    let fileId           = expect volume.createNode("\\kept.bin", false, FileAttributeNormal, emptyBytes())
    let bytesWritten     = expect volume.writeNode(fileId, 0, payload, false, false)
    Swag.require(bytesWritten == #sizeof(payload))

    let originalBlocks = volume.blockCount
    let originalFree   = volume.freeBlockCount()

    // A container can only grow, and only by something: neither of those is a size a caller
    // can reasonably have meant.
    var sameErrorOutcome: Swag.Error
    discard catch volume.grow(MinimumSize) into sameErrorOutcome
    let sameError = sameErrorOutcome.value()
    Swag.require(sameError != null)
    var smallerErrorOutcome: Swag.Error
    discard catch volume.grow(MinimumSize - 1) into smallerErrorOutcome
    let smallerError = smallerErrorOutcome.value()
    Swag.require(smallerError != null)

    let grownSize = MinimumSize + 64 * BlockRecordSize
    expect volume.grow(grownSize)
    Swag.require(volume.containerSize == grownSize)
    Swag.require(volume.blockCount == originalBlocks + 64)
    Swag.require(volume.freeBlockCount() == originalFree + 64)
    let grownPhysical = volume.physicalSize
    volume.close()

    Swag.require(expect File.info(path).size == grownPhysical)

    // The new geometry survives the round trip, and the added blocks are usable: the free list
    // is derived from what the node table references, so a block that was never published
    // would simply never be handed out.
    var reopened = expect Volume.open(path, testPassword())
    Swag.require(reopened.containerSize == grownSize)
    Swag.require(reopened.blockCount == originalBlocks + 64)

    var readBack: [64] u8
    let node      = unwrap reopened.resolve("\\kept.bin")
    let bytesRead = expect reopened.readNode(node.id, 0, readBack)
    Swag.require(bytesRead == #sizeof(readBack))
    Swag.require(Slice.equals(payload, readBack))

    let addedId       = expect reopened.createNode("\\added.bin", false, FileAttributeNormal, emptyBytes())
    let bytesWritten2 = expect reopened.writeNode(addedId, 0, payload, false, false)
    Swag.require(bytesWritten2 == #sizeof(payload))
    reopened.close()
}

#test
{
    // A growth the caller stops puts the file back to the length its durable header claims,
    // so the container opens exactly as it did before it was asked to grow.
    let path = testContainerPath("growcancel")
    defer discard catch File.delete(path)

    var volume = expect Volume.create(path, testPassword(), MinimumSize)
    discard expect volume.createNode("\\kept.bin", false, FileAttributeNormal, emptyBytes())
    volume.close()

    var progress: VolumeProgress
    progress.cancel()

    var stopped = expect Volume.open(path, testPassword())
    let previousPhysical = stopped.physicalSize
    var cancelErrorOutcome: Swag.Error
    discard catch stopped.grow(MinimumSize + 64 * BlockRecordSize, ref progress) into cancelErrorOutcome
    let cancelError = cancelErrorOutcome.value()
    Swag.require(cancelError != null)
    Swag.require(assume cast(Swagvault.Error, cancelError).kind == .Canceled)
    Swag.require(stopped.containerSize == MinimumSize)
    stopped.close()

    Swag.require(expect File.info(path).size == previousPhysical)
    var reopened = expect Volume.open(path, testPassword())
    Swag.require(reopened.containerSize == MinimumSize)
    Swag.require(reopened.resolve("\\kept.bin") != null)
    reopened.close()
}

#test
{
    // Shrinking evacuates live blocks and metadata pages from the discarded tail before the
    // authenticated geometry changes. The file and its payload survive the round trip.
    let path = testContainerPath("shrink")
    defer discard catch File.delete(path)

    const InitialSize = MinimumSize + 128 * BlockRecordSize
    var volume   = expect Volume.create(path, testPassword(), InitialSize)
    let fillerId = expect volume.createNode("\\filler.bin", false, FileAttributeNormal, emptyBytes())
    var filler: Array!{u8}
    filler.resize(MinimumBlocks * BlockSize)
    let bytesWritten = expect volume.writeNode(fillerId, 0, filler.toSlice(), false, false)
    Swag.require(bytesWritten == filler.count)
    expect volume.commit()
    let fileId = expect volume.createNode("\\kept.bin", false, FileAttributeNormal, emptyBytes())
    var payload: [2 * BlockSize] u8
    for ref value, index in payload
    {
        deref value = cast(u8, (index % 251))
    }

    let bytesWritten2 = expect volume.writeNode(fileId, 0, payload, false, false)
    Swag.require(bytesWritten2 == #sizeof(payload))
    expect volume.deleteNode(fillerId)

    // Allocation starts at the high end, so this file really occupies the part being removed.
    let before = unwrap volume.nodeById(fileId)
    Swag.require(before.blocks.count and before.blocks[0].physical >= (MinimumSize - DataOffset) / BlockRecordSize)

    expect volume.resize(MinimumSize)
    Swag.require(volume.containerSize == MinimumSize)
    Swag.require(volume.blockCount == (MinimumSize - DataOffset) / BlockRecordSize)
    let shrunkPhysical = volume.physicalSize
    volume.close()
    Swag.require(expect File.info(path).size == shrunkPhysical)

    var reopened  = expect Volume.open(path, testPassword())
    var readBack: [2 * BlockSize] u8
    let bytesRead = expect reopened.readNode(reopened.resolve("\\kept.bin")!.id, 0, readBack)
    Swag.require(bytesRead == #sizeof(readBack))
    Swag.require(Slice.equals(payload, readBack))
    reopened.close()

    // This is the recoverable state left by a process that stopped after publishing the smaller
    // header but before truncating. The next writable open completes that last step.
    var tail = expect File.open(path, .Open, .ReadWrite, .Read)
    expect tail.resize(shrunkPhysical + RandomizeChunkSize)
    tail.close()
    var recovered = expect Volume.open(path, testPassword())
    Swag.require(recovered.containerSize == MinimumSize)
    recovered.close()
    Swag.require(expect File.info(path).size == shrunkPhysical)
}

#test
{
    // Cancellation before the first relocation leaves both the authenticated geometry and the
    // physical file length unchanged.
    let path = testContainerPath("shrinkcancel")
    defer discard catch File.delete(path)

    const InitialSize = MinimumSize + 64 * BlockRecordSize
    var volume   = expect Volume.create(path, testPassword(), InitialSize)
    let fillerId = expect volume.createNode("\\filler.bin", false, FileAttributeNormal, emptyBytes())
    var filler: Array!{u8}
    filler.resize(MinimumBlocks * BlockSize)
    let bytesWritten = expect volume.writeNode(fillerId, 0, filler.toSlice(), false, false)
    Swag.require(bytesWritten == filler.count)
    expect volume.commit()
    let fileId        = expect volume.createNode("\\tail.bin", false, FileAttributeNormal, emptyBytes())
    var payload: [BlockSize] u8 = [7]
    let bytesWritten2 = expect volume.writeNode(fileId, 0, payload, false, false)
    Swag.require(bytesWritten2 == BlockSize)
    expect volume.deleteNode(fillerId)

    var progress: VolumeProgress
    progress.cancel()
    let previousPhysical = volume.physicalSize
    var cancelErrorOutcome: Swag.Error
    discard catch volume.resize(MinimumSize, ref progress) into cancelErrorOutcome
    let cancelError = cancelErrorOutcome.value()
    Swag.require(cancelError != null and assume cast(Swagvault.Error, cancelError).kind == .Canceled)
    Swag.require(volume.containerSize == InitialSize)
    volume.close()
    Swag.require(expect File.info(path).size == previousPhysical)
}

// An existing volume can refresh its camouflage repeatedly. Its logical capacity and payload
// never move, while every refresh chooses another physical length.
#test
{
    let path = testContainerPath("existing-camouflage")
    defer discard catch File.delete(path)

    var built        = expect Volume.create(path, testPassword(), MinimumSize)
    let fileId       = expect built.createNode("\\kept.bin", false, FileAttributeNormal, emptyBytes())
    var payload: [BlockSize] u8 = [73]
    let bytesWritten = expect built.writeNode(fileId, 0, payload, false, false)
    Swag.require(bytesWritten == BlockSize)
    expect built.checkpoint()
    built.close()

    var volume = expect Volume.open(path, testPassword())
    Swag.require(volume.containerSize == MinimumSize)
    let originalPhysical = volume.physicalSize
    expect volume.reapplyCamouflage()
    let firstPhysical = volume.physicalSize
    Swag.require(firstPhysical > MinimumSize)
    Swag.require(firstPhysical != originalPhysical)
    expect volume.reapplyCamouflage()
    Swag.require(volume.physicalSize > MinimumSize)
    Swag.require(volume.physicalSize != firstPhysical)
    var readBack: [BlockSize] u8
    let bytesRead = expect volume.readNode(volume.resolve("\\kept.bin")!.id, 0, readBack)
    Swag.require(bytesRead == BlockSize)
    Swag.require(Slice.equals(payload, readBack))
    volume.close()
}

// A container opened read only refuses every change, and the refusal is the file handle's.
//
// The guarantee is not a flag callers are trusted to honour: the file itself is opened without
// write access, so a change that slipped past the checks below would be refused by Windows. What
// the checks add is the *kind*, which is what the filesystem bridge turns into the NTSTATUS a
// program expects from a write-protected volume.
#test
{
    let path = testContainerPath("readonly")
    defer discard catch File.delete(path)

    var built          = expect Volume.create(path, testPassword(), MinimumSize)
    let fileId         = expect built.createNode("\\note.txt", false, FileAttributeNormal, emptyBytes())
    let stored: [4] u8 = [7, 8, 9, 10]
    let bytesWritten   = expect built.writeNode(fileId, 0, stored, false, false)
    Swag.require(bytesWritten == 4)
    expect built.commit()
    built.close()

    var volume = expect Volume.open(path, testPassword(), readOnly: true)
    defer volume.close()
    Swag.require(volume.readOnly)
    Swag.require(not volume.dirty and not volume.hasPendingChanges())
    let originalKeySlots = volume.keySlotMask

    // Reading is untouched: a read-only mount is a mount, not a refusal to open.
    let node = volume.resolve("\\note.txt")
    Swag.require(node != null)
    let nodeId    = node.id
    var readBack: [4] u8
    let bytesRead = expect volume.readNode(nodeId, 0, readBack)
    Swag.require(bytesRead == 4)
    Swag.require(Slice.equals(readBack, stored))

    // Every way in reports the same kind, whether it would have written a byte, a name, or a
    // key slot.
    func refuses(err: maybe any)->bool
    {
        if err == null
        {
            return false
        }

        switch err
        {
        case Swagvault.Error as volumeError: return volumeError.kind == .WriteProtected
        }

        return false
    }

    var writeErrorOutcome: Swag.Error
    discard catch volume.writeNode(nodeId, 0, stored, false, false) into writeErrorOutcome
    let writeError = writeErrorOutcome.value()
    Swag.require(refuses(writeError))
    var createErrorOutcome: Swag.Error
    discard catch volume.createNode("\\second.txt", false, FileAttributeNormal, emptyBytes()) into createErrorOutcome
    let createError = createErrorOutcome.value()
    Swag.require(refuses(createError))
    var renameErrorOutcome: Swag.Error
    catch volume.renameNode(nodeId, "\\other.txt", false) into renameErrorOutcome
    let renameError = renameErrorOutcome.value()
    Swag.require(refuses(renameError))
    var resizeErrorOutcome: Swag.Error
    catch volume.resizeNode(nodeId, 0) into resizeErrorOutcome
    let resizeError = resizeErrorOutcome.value()
    Swag.require(refuses(resizeError))
    var deleteErrorOutcome: Swag.Error
    catch volume.deleteNode(nodeId) into deleteErrorOutcome
    let deleteError = deleteErrorOutcome.value()
    Swag.require(refuses(deleteError))
    var commitErrorOutcome: Swag.Error
    catch volume.commit() into commitErrorOutcome
    let commitError = commitErrorOutcome.value()
    Swag.require(refuses(commitError))
    var checkpointErrorOutcome: Swag.Error
    catch volume.checkpoint() into checkpointErrorOutcome
    let checkpointError = checkpointErrorOutcome.value()
    Swag.require(refuses(checkpointError))
    var passwordErrorOutcome: Swag.Error
    catch volume.changePassword(testPassword(), secondPassword()) into passwordErrorOutcome
    let passwordError = passwordErrorOutcome.value()
    Swag.require(refuses(passwordError))
    var addPasswordErrorOutcome: Swag.Error
    discard catch volume.addPassword(secondPassword()) into addPasswordErrorOutcome
    let addPasswordError = addPasswordErrorOutcome.value()
    Swag.require(refuses(addPasswordError))
    var removePasswordErrorOutcome: Swag.Error
    catch volume.removePassword(testPassword(), secondPassword()) into removePasswordErrorOutcome
    let removePasswordError = removePasswordErrorOutcome.value()
    Swag.require(refuses(removePasswordError))

    // And nothing was staged either: a read-only mount that quietly marked the container dirty
    // would try to write it back the moment it closed.
    Swag.require(not volume.dirty and not volume.hasPendingChanges())
    Swag.require(volume.keySlotMask == originalKeySlots)
}
