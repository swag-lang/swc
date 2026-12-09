#global if WINDOWS and #command == Swag.CompilerCommand.Test
#global private

using Core

struct DirectoryCapture
{
    names: Array!{String}
    limit: u64     // Zero accepts every entry; a non-zero value models a full WinFsp buffer.
}

struct DirectoryInfoBuffer
{
    header: WinFsp.FspDirInfo
    name:   [WinFsp.FspDirInfoNameCapacity] u16
}

func captureDirectoryEntry(context: maybe *void, name: maybe [*] const u8, _: *const WinFsp.FileInfo)->u8
{
    let capture = cast(*DirectoryCapture, unwrap context)
    if capture.limit and capture.names.count >= capture.limit
    {
        return 0
    }

    capture.names.add(WinFsp.cString(name))
    return 1
}

func captured(capture: *const DirectoryCapture, name: string)->bool
{
    for value in capture.names where deref value == name
    {
        return true
    }

    return false
}

func statusForError(kind: ErrorKind)->s32
{
    var errOutcome: Swag.Error
    catch raiseVolumeError(kind) into errOutcome
    let err = errOutcome.value()
    return WinFsp.statusFromError(err)
}

#test
{
    Swag.require(WinFsp.statusBits(cast #bit (s32, 0x80070430_u32)) == 0x80070430)
    Swag.require(statusForError(.InvalidInput) == WinFsp.StatusInvalidParameter)
    Swag.require(statusForError(.SparseContainer) == WinFsp.StatusInvalidParameter)
    Swag.require(statusForError(.NotFound) == WinFsp.StatusObjectNameNotFound)
    Swag.require(statusForError(.AlreadyExists) == WinFsp.StatusObjectNameCollision)
    Swag.require(statusForError(.AccessDenied) == WinFsp.StatusAccessDenied)
    Swag.require(statusForError(.Busy) == WinFsp.StatusDeviceBusy)
    Swag.require(statusForError(.NotDirectory) == WinFsp.StatusNotADirectory)
    Swag.require(statusForError(.IsDirectory) == WinFsp.StatusFileIsDirectory)
    Swag.require(statusForError(.DirectoryNotEmpty) == WinFsp.StatusDirectoryNotEmpty)
    Swag.require(statusForError(.DiskFull) == WinFsp.StatusDiskFull)
    Swag.require(statusForError(.Corrupted) == WinFsp.StatusIoDeviceError)
    Swag.require(WinFsp.statusFromError(null, WinFsp.StatusAccessDenied) == WinFsp.StatusAccessDenied)
}

#test
{
    Swag.require(WinFsp.volumeSerialNumber(0x0123_4567_89AB_CDEF) == 0x89AB_CDEF)

    let temp = Env.getSpecialDirectory(.Temp)
    let path = Path.combine(temp, Format.toString("vault_callbacks_%.bin", Guid64.random()))
    defer discard catch File.delete(path)

    let password = cast([..] const u8, "callback password")
    var volume   = expect Volume.create(path, password, MinimumSize)
    let context  = cast(*void, ref volume)

    var total, free: u64
    var label:       [64] u8
    var callbackStatus = WinFsp.callbackGetVolumeInfo(context, ref total, ref free, ref label[0], cast(u32, #sizeof(label)))
    Swag.require(callbackStatus == WinFsp.StatusSuccess)
    Swag.require(total == volume.totalBytes())
    Swag.require(free == volume.freeBytes())
    Swag.require(WinFsp.cString(ref label[0]) == "Swag Vault")

    // A byte-limited label ends before a partial rune and leaves the caller's tail intact.
    volume.label = "Aé𐍈Z"
    let prefixes = ["", "A", "A", "Aé", "Aé", "Aé", "Aé", "Aé𐍈", "Aé𐍈Z"]
    for prefix, index in prefixes
    {
        for ref byte in label
        {
            deref byte = 0xA5
        }

        let capacity = cast(u32, (index + 1))
        callbackStatus = WinFsp.callbackGetVolumeInfo(context, ref total, ref free, ref label[0], capacity)
        Swag.require(callbackStatus == WinFsp.StatusSuccess)
        Swag.require(label[prefix.count] == 0 and label[capacity] == 0xA5)
        Swag.require(WinFsp.cString(ref label[0]) == prefix)
    }

    volume.label   = ""
    label[0]       = 0xA5
    callbackStatus = WinFsp.callbackGetVolumeInfo(context, ref total, ref free, ref label[0], 0)
    Swag.require(callbackStatus == WinFsp.StatusInvalidParameter and label[0] == 0xA5)
    callbackStatus = WinFsp.callbackGetVolumeInfo(context, ref total, ref free, ref label[0], 1)
    Swag.require(callbackStatus == WinFsp.StatusSuccess and label[0] == 0)

    callbackStatus = WinFsp.callbackSetVolumeLabel(context, ("Private").buffer)
    Swag.require(callbackStatus == WinFsp.StatusSuccess)

    var directoryId, fileId, secondFileId, thirdFileId: u64
    var info: WinFsp.FileInfo
    let sequenceBeforeCreate = volume.sequence
    callbackStatus = WinFsp.callbackCreate(context, ("\\docs").buffer, 1, FileAttributeDirectory, 0, null, 0, ref directoryId, ref info)
    Swag.require(callbackStatus == WinFsp.StatusSuccess)
    Swag.require(info.fileAttributes & FileAttributeDirectory)
    Swag.require(volume.sequence == sequenceBeforeCreate and volume.hasPendingChanges())
    WinFsp.callbackCleanup(context, directoryId, 0)
    Swag.require(volume.sequence == sequenceBeforeCreate + 1 and not volume.hasPendingChanges())

    let security: [4] u8 = [10, 20, 30, 40]
    callbackStatus = WinFsp.callbackCreate(context, ("\\docs\\data.bin").buffer, 0, FileAttributeNormal, 0, ref security[0], #sizeof(security), ref fileId, ref info)
    Swag.require(callbackStatus == WinFsp.StatusSuccess)
    Swag.require(info.indexNumber == fileId and info.fileSize == 0)
    callbackStatus = WinFsp.callbackCreate(context, ("\\docs\\second.bin").buffer, 0, FileAttributeNormal, 0, null, 0, ref secondFileId, ref info)
    Swag.require(callbackStatus == WinFsp.StatusSuccess)
    callbackStatus = WinFsp.callbackCreate(context, ("\\docs\\third.bin").buffer, 0, FileAttributeNormal, 0, null, 0, ref thirdFileId, ref info)
    Swag.require(callbackStatus == WinFsp.StatusSuccess)

    var lookupId: u64
    callbackStatus = WinFsp.callbackLookup(context, ("\\DOCS\\DATA.BIN").buffer, ref lookupId, ref info)
    Swag.require(callbackStatus == WinFsp.StatusSuccess)
    Swag.require(lookupId == fileId)
    callbackStatus = WinFsp.callbackLookup(context, ("\\missing").buffer, ref lookupId, ref info)
    Swag.require(callbackStatus == WinFsp.StatusObjectNameNotFound)

    var source: [5000] u8
    for _, i in source
    {
        source[i] = cast(u8, ((i * 13 + 5) & 0xFF))
    }

    var transferred: u32
    callbackStatus = WinFsp.callbackWrite(context, fileId, ref source[0], 0, #sizeof(source), 0, 0, ref transferred, ref info)
    Swag.require(callbackStatus == WinFsp.StatusSuccess)
    Swag.require(transferred == #sizeof(source) and info.fileSize == #sizeof(source))
    callbackStatus = WinFsp.callbackFlush(context, fileId, ref info)
    Swag.require(callbackStatus == WinFsp.StatusSuccess)

    var destination: [5000] u8
    callbackStatus = WinFsp.callbackRead(context, fileId, ref destination[0], 0, #sizeof(destination), ref transferred)
    Swag.require(callbackStatus == WinFsp.StatusSuccess)
    Swag.require(transferred == #sizeof(destination))
    Swag.require(Swag.memcmp(ref source[0], ref destination[0], #sizeof(source)) == 0)

    callbackStatus = WinFsp.callbackSetFileSize(context, fileId, 9000, 0, ref info)
    Swag.require(callbackStatus == WinFsp.StatusSuccess)
    Swag.require(info.fileSize == 9000)
    callbackStatus = WinFsp.callbackSetBasicInfo(context, fileId, FileAttributeArchive, 11, 12, 13, 14, ref info)
    Swag.require(callbackStatus == WinFsp.StatusSuccess)
    Swag.require(info.creationTime == 11 and
                 info.lastAccessTime == 12 and
                 info.lastWriteTime == 13 and
                 info.changeTime == 14)
    callbackStatus = WinFsp.callbackFlush(context, fileId, ref info)
    Swag.require(callbackStatus == WinFsp.StatusSuccess)

    var zeroTail: [32] u8
    callbackStatus = WinFsp.callbackRead(context, fileId, ref zeroTail[0], 7000, #sizeof(zeroTail), ref transferred)
    Swag.require(callbackStatus == WinFsp.StatusSuccess)
    for byte in zeroTail
    {
        Swag.require(byte == 0)
    }

    var securitySize = 0_u32
    callbackStatus = WinFsp.callbackGetSecurity(context, fileId, null, ref securitySize)
    Swag.require(callbackStatus == WinFsp.StatusSuccess)
    Swag.require(securitySize == #sizeof(security))
    var shortSecurity: [2] u8
    securitySize   = #sizeof(shortSecurity)
    callbackStatus = WinFsp.callbackGetSecurity(context, fileId, ref shortSecurity[0], ref securitySize)
    Swag.require(callbackStatus == WinFsp.StatusBufferOverflow)
    var readSecurity: [4] u8
    securitySize   = #sizeof(readSecurity)
    callbackStatus = WinFsp.callbackGetSecurity(context, fileId, ref readSecurity[0], ref securitySize)
    Swag.require(callbackStatus == WinFsp.StatusSuccess)
    Swag.require(Swag.memcmp(ref security[0], ref readSecurity[0], #sizeof(security)) == 0)

    let replacementSecurity: [3] u8 = [7, 8, 9]
    callbackStatus = WinFsp.callbackSetSecurity(context, fileId, ref replacementSecurity[0], #sizeof(replacementSecurity))
    Swag.require(callbackStatus == WinFsp.StatusSuccess)

    var rootCapture: DirectoryCapture
    var complete:    u8
    callbackStatus = WinFsp.callbackReadDirectory(context, 1, null, ref captureDirectoryEntry, ref rootCapture, ref complete)
    Swag.require(callbackStatus == WinFsp.StatusSuccess)
    Swag.require(complete == 1 and captured(ref rootCapture, "docs"))

    var childCapture: DirectoryCapture
    complete       = 0
    callbackStatus = WinFsp.callbackReadDirectory(context, directoryId, null, ref captureDirectoryEntry, ref childCapture, ref complete)
    Swag.require(callbackStatus == WinFsp.StatusSuccess)
    Swag.require(complete == 1 and
                 captured(ref childCapture, ".") and
                 captured(ref childCapture, "..") and
                 captured(ref childCapture, "data.bin"))
    var storedName: String
    callbackStatus = WinFsp.callbackGetDirInfoByName(context, directoryId, ("DATA.BIN").buffer, ref info, ref storedName)
    Swag.require(callbackStatus == WinFsp.StatusSuccess and storedName == "data.bin")

    var firstPage: DirectoryCapture
    firstPage.limit = 3
    complete        = 0
    callbackStatus  = WinFsp.callbackReadDirectory(context, directoryId, null, ref captureDirectoryEntry, ref firstPage, ref complete)
    Swag.require(callbackStatus == WinFsp.StatusSuccess)
    Swag.require(not complete and firstPage.names.count == 3 and firstPage.names[2] == "data.bin")

    var secondPage: DirectoryCapture
    complete       = 0
    callbackStatus = WinFsp.callbackReadDirectory(context, directoryId, ("data.bin").buffer, ref captureDirectoryEntry, ref secondPage, ref complete)
    Swag.require(callbackStatus == WinFsp.StatusSuccess)
    Swag.require(complete and
                 secondPage.names.count == 2 and
                 secondPage.names[0] == "second.bin" and
                 secondPage.names[1] == "third.bin")

    callbackStatus = WinFsp.callbackCanDelete(context, directoryId)
    Swag.require(callbackStatus == WinFsp.StatusDirectoryNotEmpty)
    callbackStatus = WinFsp.callbackCanDelete(context, 1)
    Swag.require(callbackStatus == WinFsp.StatusAccessDenied)
    callbackStatus = WinFsp.callbackRead(context, directoryId, ref destination[0], 0, 1, ref transferred)
    Swag.require(callbackStatus == WinFsp.StatusFileIsDirectory)
    callbackStatus = WinFsp.callbackSetFileSize(context, directoryId, 1, 0, ref info)
    Swag.require(callbackStatus == WinFsp.StatusFileIsDirectory)
    callbackStatus = WinFsp.callbackReadDirectory(context, fileId, null, ref captureDirectoryEntry, ref childCapture, ref complete)
    Swag.require(callbackStatus == WinFsp.StatusNotADirectory)

    callbackStatus = WinFsp.callbackRename(context, fileId, ("\\docs\\data.bin").buffer, ("\\docs\\renamed.bin").buffer, 0)
    Swag.require(callbackStatus == WinFsp.StatusSuccess)

    var mountContext = WinFsp.NativeMountContext{volume: ref volume}
    var fileSystem   = WinFsp.FspFileSystem{userContext: ref mountContext}
    var entry: DirectoryInfoBuffer
    let queryName    = Utf16.toZeroTerminated("RENAMED.BIN")
    let expectedName = Utf16.fromUtf8("renamed.bin")
    entry.name[expectedName.count] = 0xFFFF
    callbackStatus = WinFsp.fspGetDirInfoByName(ref fileSystem, WinFsp.contextFromId(directoryId), queryName.buffer, ref entry.header)
    Swag.require(callbackStatus == WinFsp.StatusSuccess)
    Swag.require(entry.header.size == #sizeof(WinFsp.FspDirInfo) + expectedName.count * #sizeof(u16))
    Swag.require(Slice.equals(entry.name[until expectedName.count], expectedName.toSlice()))
    Swag.require(entry.name[expectedName.count] == 0xFFFF)

    WinFsp.callbackCleanup(context, fileId, WinFsp.CleanupDelete)
    WinFsp.callbackCleanup(context, secondFileId, WinFsp.CleanupDelete)
    WinFsp.callbackCleanup(context, thirdFileId, WinFsp.CleanupDelete)
    callbackStatus = WinFsp.callbackCanDelete(context, directoryId)
    Swag.require(callbackStatus == WinFsp.StatusSuccess)
    WinFsp.callbackCleanup(context, directoryId, WinFsp.CleanupDelete)
    volume.close()

    var reopened = expect Volume.open(path, password)
    Swag.require(reopened.label == "Private")
    Swag.require(reopened.resolve("\\docs") == null)
    reopened.close()
}

#test
{
    // No ordinary test run may reach the elevation path. An automated run has
    // nobody to accept a Windows consent dialog, so a test that regressed into
    // mounting would hang rather than fail. The guardian refuses outright in
    // this build, and the mounting harness is not even compiled into it.
    Swag.require(not WinFsp.canRequestElevation())
    var elevationRefusedOutcome: Swag.Error
    discard catch WinFsp.ensurePortableGuardian() into elevationRefusedOutcome
    let elevationRefused = elevationRefusedOutcome.value()
    Swag.require(elevationRefused != null)
}

#test
{
    let temp = Env.getSpecialDirectory(.Temp)
    let path = Path.combine(temp, Format.toString("vault_batch_rename_%.bin", Guid64.random()))
    defer discard catch File.delete(path)
    let password: [..] const u8 = cast([..] const u8, "batch rename password")
    let security: [..] const u8 = cast([..] const u8, "")
    var volume = expect Volume.create(path, password, MinimumSize)
    discard expect volume.createNode("\\vid1", true, FileAttributeDirectory, security)
    let occupied = expect volume.createNode("\\vid1\\clip (1).mp4", false, FileAttributeNormal, security)

    const FileCount = 12
    var ids: [FileCount] u64
    for i in FileCount
    {
        let source = Format.toString("\\vid1\\source-%.mp4", i)
        ids[i] = expect volume.createNode(source, false, FileAttributeNormal, security)
        let bytes: [1] u8 = [cast(u8, (i + 1))]
        let bytesWritten  = expect volume.writeNode(ids[i], 0, bytes, false, false)
        Swag.require(bytesWritten == 1)
    }

    expect volume.commit()
    for i in FileCount
    {
        let source      = Format.toString("\\vid1\\source-%.mp4", i)
        let destination = Format.toString("\\vid1\\clip (%).mp4", i + 2)

        // WinFsp dispatchers do not inherit the main thread's initialized error allocator.
        let previous = Swag.getContext()
        defer Swag.setContext(previous)
        var context: Swag.Context
        context.allocator        = previous.allocator
        context.defaultAllocator = previous.defaultAllocator
        context.runtimeFlags     = previous.runtimeFlags
        Swag.setContext(context)
        defer context.errorAllocator.release()

        let callbackStatus = WinFsp.callbackRename(ref volume, ids[i], source.buffer, ("\\vid1\\CLIP (1).MP4").buffer, 0)
        Swag.require(callbackStatus == WinFsp.StatusObjectNameCollision)
        Swag.require(volume.resolve(source)!.id == ids[i])
        Swag.require(volume.resolve("\\vid1\\clip (1).mp4")!.id == occupied)
        let callbackStatus2 = WinFsp.callbackRename(ref volume, ids[i], source.buffer, destination.buffer, 0)
        Swag.require(callbackStatus2 == WinFsp.StatusSuccess)
        Swag.require(volume.resolve(source) == null and volume.resolve(destination)!.id == ids[i])
        WinFsp.callbackCleanup(ref volume, ids[i], 0)
    }

    volume.close()
    var reopened = expect Volume.open(path, password)
    for i in FileCount
    {
        let destination = Format.toString("\\vid1\\clip (%).mp4", i + 2)
        let node        = reopened.resolve(destination)
        Swag.require(node != null and node.id == ids[i])
        var bytes: [1] u8
        let bytesRead = expect reopened.readNode(ids[i], 0, bytes)
        Swag.require(bytesRead == 1 and bytes[0] == i + 1)
    }
}
