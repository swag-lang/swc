#global #[Swag.StrictSafety]
#global if Core.WINDOWS and #hastag("vault.integration")

using Core, Gui, Win32

namespace Integration
{
    #[Swag.CallingConvention(.C)]
    alias FspSxsIdentFn = func()->[*] const u16

    // A harness step that did not go as planned, with the sentence its report prints.
    struct HarnessError
    {
        using base: Swag.BaseError
    }

    func harnessError(message: string)->HarnessError => {base: Swag.BaseError{Errors.mkString(message)}}

    const PasswordText            = "integration horse battery staple"
    const WrongPasswordText       = "definitely not the password"
    const VisibilityProbeArgument = "--integration-drive-probe"
    const AccessBenchmarkArgument = "--integration-access-benchmark"
    const PreviewMountArgument    = "--integration-preview-mount"
    const ContainerSize           = 64_u64 * 1024 * 1024
    const LargeMoveSize           = 16_u64 * 1024 * 1024 + 37
    const BatchRenameCount        = 24
    const FileAttributeReadOnly   = 0x00000001_u32
    const FileAttributeNormal     = 0x00000080_u32
    const MoveReplaceExisting     = 0x00000001_u32

    var g_CheckCount: u32
    var g_Failure:    String

    func isVisibilityProbeInvocation()->bool
    {
        let args = Env.arguments()
        return args.count >= 3 and args[1] == VisibilityProbeArgument
    }

    func isAccessBenchmarkInvocation()->bool
    {
        let args = Env.arguments()
        return args.count >= 2 and args[1] == AccessBenchmarkArgument
    }

    func isPreviewMountInvocation()->bool
    {
        let args = Env.arguments()
        return args.count >= 3 and args[1] == PreviewMountArgument
    }

    func runVisibilityProbe()->s32
    {
        let args = Env.arguments()
        if args.count < 3
        {
            return 2
        }

        let payload = "VISIBLE"
        var writeErrorOutcome: Swag.Error
        discard catch File.writeAllText(args[2], payload) into writeErrorOutcome
        let writeError = writeErrorOutcome.value()
        return writeError == null ? 0 : 1
    }

    #[Swag.Propagate]
    func shellRenameItems(paths: [..] const String, name: string) fail
    {
        verify(Win32.CoInitializeEx(null, Win32.COINIT_APARTMENTTHREADED) >= 0, "the Shell rename test needs a COM apartment")
        defer Win32.CoUninitialize()

        var classId     = Win32.GUID{0x3AD05575, 0x8857, 0x4850, [0x92, 0x77, 0x11, 0xB8, 0x5B, 0xDB, 0x8E, 0x09]}
        var interfaceId = Win32.GUID{0x947AAB5F, 0x0A5C, 0x4C13, [0xB4, 0xD6, 0x4B, 0xF7, 0x83, 0x6F, 0xC9, 0xF8]}
        var raw: Win32.LPVOID
        verify(Win32.CoCreateInstance(ref classId, null, Win32.CLSCTX_INPROC_SERVER, ref interfaceId, ref raw) >= 0, "Windows must create the Shell file operation")
        let operation = cast(*IFileOperation, unwrap raw)
        defer discard (operation.lpVtbl.base.Release)(cast(*Win32.IUnknown, unwrap raw))

        var idLists: Array!{PIDLIST_ABSOLUTE}
        defer
        {
            for idList in idLists
            {
                Win32.CoTaskMemFree(cast(LPVOID, idList))
            }
        }

        for path in paths
        {
            // Shell parsing does not perform the slash conversion accepted by Win32 file APIs.
            var shellPath = String.from(deref path)
            shellPath.replace('/', "\\")
            let path16 = Utf16.toZeroTerminated(shellPath)
            var idList: PIDLIST_ABSOLUTE
            let status = SHParseDisplayName(path16.storage(), null, ref idList, 0, null)
            verify(status >= 0, Format.toString("the Shell cannot resolve [[%]] (HRESULT 0x%{X})", shellPath, cast #bit (u32, status)))
            idLists.add(idList)
        }

        var items: maybe *IShellItemArray
        verify(SHCreateShellItemArrayFromIDLists(cast(u32, idLists.count), cast([*] const PCIDLIST_ABSOLUTE, idLists.storage()), ref items) >= 0, "the Shell must collect the batch rename sources")
        defer discard (items!.lpVtbl.Release)(cast(*IUnknown, cast(*void, items)))

        // Suppress UI, stop on errors, and let Windows choose numbered names while keeping extensions.
        const Flags = 0x0004_u32 | 0x0008 | 0x0010 | 0x0400 | 0x00100000 | 0x00200000
        verify((operation.lpVtbl.SetOperationFlags)(operation, Flags) >= 0, "the Shell must accept the batch rename options")
        let name16 = Utf16.toZeroTerminated(name)
        verify((operation.lpVtbl.RenameItems)(operation, cast(*IUnknown, cast(*void, unwrap items)), name16.storage()) >= 0, "the Shell must queue every file under the same requested name")
        verify((operation.lpVtbl.PerformOperations)(operation) >= 0, "the Shell must complete the batch rename")
        var aborted: s32
        verify((operation.lpVtbl.GetAnyOperationsAborted)(operation, ref aborted) >= 0 and not aborted, "the Shell must not skip any batch rename")
    }

    func password()->[..] const u8      => PasswordText
    func wrongPassword()->[..] const u8 => WrongPasswordText

    func verify(condition: bool, message: string) fail
    {
        if not condition
        {
            fail harnessError(Format.toString("Integration check failed: %", message))
        }

        g_CheckCount += 1
    }

    func allZero(bytes: [..] const u8)->bool
    {
        for byte in bytes where byte != 0
        {
            return false
        }

        return true
    }

    func driveRoot(mountPoint: string)->String
        => Format.toString("%\\", mountPoint)

    func containsDriveLetter(letters: [..] const rune, expected: rune)->bool
    {
        for letter in letters where letter == expected
        {
            return true
        }

        return false
    }

    func findFreeMountPoint()->String fail
    {
        let available = WinFsp.availableDriveLetters()
        for offset in 23
        {
            let index = 25_u32 - cast(u32, offset)
            if containsDriveLetter(available.toSlice(), cast(rune, ('A' + index)))
            {
                return Format.toString("%:", cast(rune, ('A' + index)))
            }
        }

        fail harnessError("No unused drive letter is available for the integration sandbox.")
    }

    func movePath(existing, replacement: string, replace = false) fail
    {
        let existing16    = Utf16.toZeroTerminated(existing)
        let replacement16 = Utf16.toZeroTerminated(replacement)
        catch MoveFileExW(existing16.buffer, replacement16.buffer, replace ? MoveReplaceExisting : 0) as e { fail harnessError(Format.toString("Cannot rename [[%]] to [[%]]: %.", existing, replacement, Errors.message(e))) }
    }

    func setAttributes(path: string, attributes: u32) fail
    {
        let path16 = Utf16.toZeroTerminated(path)
        if not SetFileAttributesW(path16.buffer, attributes)
        {
            fail harnessError(Format.toString("Windows error %: cannot set attributes on [[%]].", GetLastError(), path))
        }
    }

    func attributes(path: string)->u32
    {
        let path16 = Utf16.toZeroTerminated(path)
        var errorOutcome: Swag.Error
        var attributes:   #decltype(expect GetFileAttributesW(path16.buffer))
        catch { attributes = try GetFileAttributesW(path16.buffer) } into errorOutcome
        let error = errorOutcome.value()
        return error != null ? INVALID_FILE_ATTRIBUTES : attributes
    }

    #[Swag.Propagate]
    func verifyFinalPath(path: string, storedPath: string = "") fail
    {
        let path16 = Utf16.toZeroTerminated(path)

        // Match Python's realpath: query metadata with all sharing modes and allow directories.
        let handle = CreateFileW(path16.buffer, 0, 7, null, 3, 0x02000000, null)
        verify(handle != WinFsp.InvalidHandle, Format.toString("Windows cannot open [[%]] for path resolution", path))
        defer CloseHandle(handle)

        var buffer: [32768] u16
        let count = GetFinalPathNameByHandleW(handle, buffer.buffer, cast(u32, buffer.count), 0)
        verify(count != 0 and count < buffer.count, Format.toString("Windows cannot resolve [[%]] from its handle (error %)", path, GetLastError()))
        let resolved = Utf8.fromUtf16(Swag.makeSlice(buffer.buffer, count))
        var expected = String.from(storedPath.count ? storedPath : path)
        expected.replace('/', "\\")

        // WinFsp may return a UNC path for the mounted drive letter.
        verify(Utf8.endsWith(resolved, expected[2 to]), Format.toString("Windows resolved [[%]] as [[%]] instead of [[%]]", path, resolved, expected))
        let resolved16 = Utf16.toZeroTerminated(resolved)
        let reopened   = CreateFileW(resolved16.buffer, 0, 7, null, 3, 0x02000000, null)
        verify(reopened != WinFsp.InvalidHandle, Format.toString("Windows cannot reopen the resolved path [[%]]", resolved))
        defer CloseHandle(reopened)
    }

    #[Swag.Propagate]
    func verifyDirectoryEntryName(path: string, expected: string) fail
    {
        let path16 = Utf16.toZeroTerminated(path)
        var data: WIN32_FIND_DATAW
        let handle = FindFirstFileW(path16.buffer, ref data)
        defer discard FindClose(handle)
        let name = WinFsp.stringFromWide(data.cFileName.buffer)
        verify(name == expected, Format.toString("Windows listed [[%]] as [[%]] instead of [[%]]", path, name, expected))
    }

    func removeDirectory(path: string) fail
    {
        let path16 = Utf16.toZeroTerminated(path)
        catch RemoveDirectoryW(path16.buffer) as e { fail harnessError(Format.toString("Cannot remove directory [[%]]: %.", path, Errors.message(e))) }
    }

    #[Swag.Propagate]
    func verifyDirectoryNotifications(parent: string) fail
    {
        var watcher = Directory.watch(parent, {filter: .DirectoryName})
        let pending = watcher.next(0)
        verify(pending.status == .TimedOut, "the directory watch must be ready before creation")

        let folder = Path.combine(parent, "New Folder")
        Directory.create(folder)
        let created = watcher.next(3000)
        verify(created.changes.count == 1 and created.changes[0].kind == .Added,
               "Windows must announce the new folder")
        let createdName = Path.fileName(created.changes[0].path)
        verify(createdName == "New Folder", Format.toString("Windows announced creation as [[%]]", createdName))

        let renamed = Path.combine(parent, "xxxx")
        movePath(folder, renamed)
        let changed = watcher.next(3000)
        verify(changed.changes.count == 1 and changed.changes[0].kind == .Renamed,
               "Windows must announce the folder rename")
        let change = ref changed.changes[0]
        verify(Path.fileName(change.oldPath) == "New Folder" and Path.fileName(change.path) == "xxxx",
               Format.toString("Windows announced the rename from [[%]] to [[%]]", change.oldPath, change.path))
        removeDirectory(renamed)
    }

    func containsEntry(entries: [..] const File.FileInfo, name: string)->bool
    {
        for entry in entries where (Path.fileName(entry.fullName) orelse "") == name
        {
            return true
        }

        return false
    }

    func resultPath()->String
    {
        let executableDirectory = Path.directoryName(Env.executablePath()) orelse ""
        return Path.combine(executableDirectory, "integration-result.txt")
    }

    func trace(message: string)
    {
        var stream = catch File.open(resultPath(), .Append, .Write, .Read)
        {
            return
        }

        discard catch stream.write(message.buffer, message.count)
        discard catch stream.write(("\n").buffer, 1)
        stream.close()
    }

    #[Swag.NoCopy]
    struct Sandbox
    {
        root:          String
        container:     String
        source:        String
        recovered:     String
        mountPoint:    String
        mounted:       maybe *WinFsp.MountedVolume
        mountedActive: bool
    }

    impl Sandbox
    {
        func create()->Sandbox fail
        {
            var result: #returntype
            let temp = Env.getSpecialDirectory(.Temp)
            if temp.isEmpty()
            {
                fail harnessError("Windows did not provide a temporary directory for the sandbox.")
            }

            result.root = Path.combine(temp, Format.toString("vault-integration-%", Guid64.random()))
            try Directory.create(result.root)
            result.container  = Path.combine(result.root, "integration")
            result.source     = Path.combine(result.root, "external-source.bin")
            result.recovered  = Path.combine(result.root, "recovered-from-volume.bin")
            result.mountPoint = try findFreeMountPoint()
            return result
        }

        mtd mountVolume(passwordBytes: [..] const u8, protectionPassword: [..] const u8 = "") fail
        {
            if .mountedActive
            {
                fail harnessError("The integration volume is already mounted.")
            }

            let mounted = Memory.new!{WinFsp.MountedVolume}()
            discard catch mounted.open(.container, passwordBytes, .mountPoint, protectionPassword: protectionPassword) as e
            {
                Memory.delete(mounted)
                fail e
            }

            .mounted       = mounted
            .mountedActive = true
        }

        mtd unmountVolume() fail
        {
            if not .mountedActive
            {
                return
            }

            let mounted = unwrap .mounted
            try mounted.close()
            Memory.delete(mounted)
            .mounted       = null
            .mountedActive = false
        }

        mtd cleanup()
        {
            if .mountedActive
            {
                let mounted = unwrap .mounted
                discard catch mounted.close(force: true)
                Memory.delete(mounted)
                .mounted       = null
                .mountedActive = false
            }

            if not .root.isEmpty()
            {
                WinFsp.removeRuntimeTree(.root)
            }
        }

        mtd closeSandbox() fail
        {
            if .mountedActive
            {
                try .unmountVolume()
            }

            WinFsp.removeRuntimeTree(.root)
            if Directory.exists(.root)
            {
                fail harnessError(Format.toString("The integration sandbox could not be removed: %", .root))
            }

            .root.clear()
        }

        mtd opDrop() { .cleanup() }
    }

    func createPayload(size: u64)->Array!{u8} fail
    {
        var result: #returntype
        result.resize(size)
        try Core.Crypto.randomBytes(result.toSlice())
        return result
    }

    func batchRenamePayload(index: u64)->[113] u8
    {
        var result: #returntype
        for byteIndex in result.count
        {
            result[byteIndex] = cast(u8, ((index * 31 + byteIndex * 17) & 0xFF))
        }

        return result
    }

    #[Swag.Propagate]
    func verifyNumberedBatch(bulk: string) fail
    {
        for index in BatchRenameCount
        {
            let numbered = Path.combine(bulk, Format.toString("video (%).mp4", index + 1))
            let bytes    = File.readAllBytes(numbered)
            verify(Slice.equals(bytes.toSlice(), batchRenamePayload(index)),
                   Format.toString("the numbered file [[%]] must retain its original contents", numbered))
        }
    }

    #[Swag.Propagate]
    func runFilesystemScenarios(box: *Sandbox, original: [..] const u8)->Array!{String} fail
    {
        let root      = driveRoot(box.mountPoint)
        let documents = Path.combine(root, "Documents")
        let nested    = Path.combine(documents, "Nested")
        trace("FS: create nested directories")
        Directory.create(documents)
        verifyDirectoryNotifications(documents)
        Directory.create(nested)
        verify(Directory.exists(documents) and Directory.exists(nested), "nested directories must be creatable")

        let persistent = Path.combine(nested, "external-copy.bin")
        trace("FS: external copy round trip")
        File.duplicate(persistent, box.source)
        verify(File.exists(persistent), "an external file must copy into the mounted drive")
        File.duplicate(box.recovered, persistent)
        let firstRecovery = File.readAllBytes(box.recovered)
        verify(Slice.equals(original, firstRecovery.toSlice()), "a copied file must survive a round trip through the mounted drive")

        trace("FS: resolve and reopen final paths from handles")
        verifyFinalPath(root)
        verifyFinalPath(nested)
        let upperNested = Path.combine(root, "DOCUMENTS", "NESTED")
        verifyFinalPath(upperNested, nested)
        verifyDirectoryEntryName(upperNested, "Nested")
        verifyFinalPath(persistent)

        let empty = Path.combine(documents, "empty.txt")
        trace("FS: empty file")
        File.writeAllText(empty, "")
        verify(File.exists(empty) and File.openRead(empty).size() == 0, "zero-length files must be supported")

        let unicode = Path.combine(documents, "résumé-東京.txt")
        trace("FS: Unicode file")
        let unicodePayload = "UTF-8 names are preserved"
        File.writeAllText(unicode, unicodePayload)
        let unicodeRead = File.readAllText(unicode)
        verify(unicodeRead == unicodePayload, "Unicode file names and text must round-trip")
        verifyFinalPath(unicode)

        let overwrite = Path.combine(documents, "overwrite.bin")
        trace("FS: overwrite and append")
        let first:  [7] u8 = [1, 2, 3, 4, 5, 6, 7]
        let second: [3] u8 = [9, 8, 7]
        File.writeAllBytes(overwrite, first)
        File.writeAllBytes(overwrite, second)
        let overwritten = File.readAllBytes(overwrite)
        verify(Slice.equals(overwritten.toSlice(), second), "overwriting must truncate and replace an existing file")

        var appendStream     = File.open(overwrite, .Append, .Write, .Zero)
        let appended: [4] u8 = [6, 5, 4, 3]
        discard appendStream.write(ref appended[0], #sizeof(appended))
        appendStream.close()
        let afterAppend = File.readAllBytes(overwrite)
        let expectedAppend: [7] u8 = [9, 8, 7, 6, 5, 4, 3]
        verify(Slice.equals(afterAppend.toSlice(), expectedAppend), "append mode must add data at end of file")

        let sparse = Path.combine(documents, "sparse.bin")
        trace("FS: sparse file")
        var sparseStream = File.open(sparse, .CreateNew, .Write, .Zero)
        sparseStream.seek(.Begin, 128 * 1024 + 17)
        let marker: [5] u8 = [0x51, 0x52, 0x53, 0x54, 0x55]
        discard sparseStream.write(ref marker[0], #sizeof(marker))
        sparseStream.close()
        let sparseData = File.readAllBytes(sparse)
        verify(sparseData.count == 128 * 1024 + 17 + #sizeof(marker), "a sparse write must extend the file to the requested offset")
        verify(allZero(Swag.makeSlice(sparseData.buffer, 128 * 1024 + 17)), "sparse holes must read back as zero")
        verify(Swag.memcmp(sparseData.storage() + 128 * 1024 + 17, ref marker[0], #sizeof(marker)) == 0, "the sparse tail must retain its data")

        let renamed = Path.combine(documents, "renamed.bin")
        trace("FS: file and directory rename")
        movePath(overwrite, renamed)
        verify(not File.exists(overwrite) and File.exists(renamed), "files must be renameable")

        // Explorer computes progress while cached writes and namespace notifications are still
        // active. WinFsp 2.1 could deadlock in that overlap and leave Explorer waiting forever.
        // Keep a real multi-megabyte payload in this scenario: the subsequent move must remain a
        // bounded metadata operation and preserve the file without copying its encrypted blocks.
        let largeSource      = Path.combine(documents, "large-move-source.bin")
        let largeDestination = Path.combine(nested, "large-move-destination.bin")
        trace("FS: large file move between directories")
        var largePayload = createPayload(LargeMoveSize)
        File.writeAllBytes(largeSource, largePayload.toSlice())
        movePath(largeSource, largeDestination)
        let movedLargeStream = File.openRead(largeDestination)
        let movedSize        = movedLargeStream.size()
        movedLargeStream.close()
        verify(not File.exists(largeSource) and movedSize == LargeMoveSize, "a large moved file must retain its size and destination")

        let renamedNested = Path.combine(documents, "Renamed-Nested")
        let caseRenamed   = Path.combine(documents, "NESTED")
        movePath(nested, caseRenamed)
        verifyDirectoryEntryName(nested, "NESTED")
        verifyFinalPath(nested, caseRenamed)
        movePath(caseRenamed, renamedNested)
        verifyFinalPath(renamedNested)
        let movedPersistent = Path.combine(renamedNested, "external-copy.bin")
        let movedLargePath  = Path.combine(renamedNested, "large-move-destination.bin")
        verify(not Directory.exists(nested) and File.exists(movedPersistent) and File.exists(movedLargePath), "directories with children must be renameable")

        let replacementSource = Path.combine(documents, "replacement-source.bin")
        trace("FS: rename with replacement")
        let replacementTarget        = Path.combine(documents, "replacement-target.bin")
        let replacementBytes: [5] u8 = [21, 22, 23, 24, 25]
        File.writeAllBytes(replacementSource, replacementBytes)
        File.writeAllBytes(replacementTarget, first)
        movePath(replacementSource, replacementTarget, true)
        let replacementRead = File.readAllBytes(replacementTarget)
        verify(not File.exists(replacementSource) and Slice.equals(replacementRead.toSlice(), replacementBytes), "rename with replacement must atomically replace the destination")

        let readOnlyPath = Path.combine(documents, "readonly.bin")
        trace("FS: read-only attributes")
        File.writeAllBytes(readOnlyPath, first)
        setAttributes(readOnlyPath, FileAttributeReadOnly)
        verify((attributes(readOnlyPath) & FileAttributeReadOnly) != 0, "read-only attributes must be reported")
        var readonlyErrorOutcome: Swag.Error
        discard catch File.writeAllBytes(readOnlyPath, second) into readonlyErrorOutcome
        let readonlyError = readonlyErrorOutcome.value()
        verify(readonlyError != null, "writes to read-only files must be rejected")
        setAttributes(readOnlyPath, FileAttributeNormal)
        File.writeAllBytes(readOnlyPath, second)
        verify(Slice.equals(File.readAllBytes(readOnlyPath).toSlice(), second), "clearing read-only must allow writes again")

        let disposable = Path.combine(documents, "disposable.txt")
        trace("FS: file and directory deletion")
        File.writeAllBytes(disposable, first)
        File.delete(disposable)
        verify(not File.exists(disposable), "files must be deletable")
        let emptyDirectory = Path.combine(documents, "Empty-Directory")
        Directory.create(emptyDirectory)
        removeDirectory(emptyDirectory)
        verify(not Directory.exists(emptyDirectory), "empty directories must be deletable")

        let bulk = Path.combine(documents, "Bulk")
        trace("FS: bulk directory enumeration")
        Directory.create(bulk)
        for index in BatchRenameCount
        {
            let name = Path.combine(bulk, Format.toString("item-%.bin", index))
            File.writeAllBytes(name, batchRenamePayload(index))
        }

        let entries     = Directory.enumerateFiles(bulk)
        let scannedBulk = entries.count == BatchRenameCount and
                          containsEntry(entries.toSlice(), "item-0.bin") and
                          containsEntry(entries.toSlice(), "item-23.bin")
        verify(scannedBulk, "directory scans must return every created file")

        trace("FS: batch rename with name collisions")
        let occupied = Path.combine(bulk, "occupied.bin")
        File.writeAllBytes(occupied, first)
        let occupied16 = Utf16.toZeroTerminated(occupied)
        var renamePaths: Array!{String}
        for index in BatchRenameCount
        {
            let source   = Path.combine(bulk, Format.toString("item-%.bin", index))
            let source16 = Utf16.toZeroTerminated(source)
            var collisionOutcome: Swag.Error
            catch MoveFileExW(source16.buffer, occupied16.buffer, 0) into collisionOutcome
            let collision = collisionOutcome.value()
            var error: u64
            if collision is Swag.SystemError as system
            {
                error = system.errorID
            }

            verify(collision != null and (error == 183 or error == 80), "a rename to an occupied name must report a name collision")
            verify(File.exists(source) and Slice.equals(File.readAllBytes(occupied).toSlice(), first), "a refused rename must preserve both files")

            let destination = Path.combine(bulk, Format.toString("clip (%).mp4", index + 1))
            renamePaths.add(destination)
            movePath(source, destination)
            let renamedBytes = File.readAllBytes(destination)
            verify(not File.exists(source), "batch renames must remove every old file name")
            verify(Slice.equals(renamedBytes.toSlice(), batchRenamePayload(index)), "batch renames must preserve file contents")
        }

        trace("FS: Shell batch rename with automatic numbering")

        // Seed the first number, as an Explorer batch rename does; the Shell chooses the rest.
        shellRenameItems(renamePaths.toSlice(), "video (1).mp4")
        for ref path in renamePaths
        {
            verify(not File.exists(deref path), "the Shell batch rename must remove every old file name")
        }

        verifyNumberedBatch(bulk)

        // The Shell can change extension casing. Keep the exact spelling it published.
        let numberedEntries = Directory.enumerateFiles(bulk)
        verify(numberedEntries.count == BatchRenameCount + 1 and containsEntry(numberedEntries.toSlice(), "occupied.bin"),
               "the renamed directory must contain the numbered files and the collision target")
        var batchNames: Array!{String}
        for ref entry in numberedEntries
        {
            batchNames.add(unwrap Path.fileName(entry.fullName))
        }

        let documentsEntries = Directory.enumerate(documents, {})
        let scannedDocuments = containsEntry(documentsEntries.toSlice(), "Renamed-Nested") and
                               containsEntry(documentsEntries.toSlice(), "résumé-東京.txt") and
                               containsEntry(documentsEntries.toSlice(), "Bulk")
        verify(scannedDocuments, "mixed file and directory scans must preserve names")
        return batchNames
    }

    #[Swag.Propagate]
    func runPersistenceScenarios(box: *Sandbox, original: [..] const u8, batchNames: [..] const String) fail
    {
        box.unmountVolume()
        verify(not Directory.exists(driveRoot(box.mountPoint)), "the drive letter must disappear after unmount")

        var rejected: WinFsp.MountedVolume
        var passwordErrorOutcome: Swag.Error
        discard catch rejected.open(box.container, wrongPassword(), box.mountPoint) into passwordErrorOutcome
        let passwordError = passwordErrorOutcome.value()
        rejected.close()
        verify(passwordError != null, "a wrong password must not mount the container")
        verify(not Directory.exists(driveRoot(box.mountPoint)), "a rejected password must not leave a drive mounted")

        box.mountVolume(password())
        verify(Directory.exists(driveRoot(box.mountPoint)), "the same container must remount on the same free letter")

        let root           = driveRoot(box.mountPoint)
        let persisted      = Path.combine(root, "Documents", "Renamed-Nested", "external-copy.bin")
        let recoveredAgain = Path.combine(box.root, "recovered-after-remount.bin")
        File.duplicate(recoveredAgain, persisted)
        let bytes = File.readAllBytes(recoveredAgain)
        verify(Slice.equals(original, bytes.toSlice()), "file contents must persist across unmount and remount")

        let bulk    = Path.combine(root, "Documents", "Bulk")
        let entries = Directory.enumerateFiles(bulk)
        verify(entries.count == batchNames.count, "the renamed directory must keep its file count across remount")
        for ref name in batchNames
        {
            verify(containsEntry(entries.toSlice(), deref name), Format.toString("remount must preserve the exact file name [[%]]", deref name))
        }

        verifyNumberedBatch(bulk)

        let newAfterRemount = Path.combine(root, "created-after-remount.txt")
        let text = "mounted twice"
        File.writeAllText(newAfterRemount, text)
        verify(File.readAllText(newAfterRemount) == text, "the remounted drive must remain writable")

        box.unmountVolume()
        verify(not Directory.exists(driveRoot(box.mountPoint)), "the final unmount must release the drive letter")
    }

    #[Swag.Propagate]
    func runHiddenScenarios() fail
    {
        var box   = Sandbox.create()
        var outer = Volume.create(box.container, password(), ContainerSize)
        outer.close()
        const HiddenPassword = "independent hidden integration access"
        var hidden = Volume.createHidden(box.container, password(), HiddenPassword, 16_u64 * 1024 * 1024)
        hidden.close()
        box.mountVolume(HiddenPassword)
        let secret = Path.combine(driveRoot(box.mountPoint), "secret.txt")
        File.writeAllBytes(secret, "hidden integration bytes")
        trace("HIDDEN: unmount hidden write")
        box.unmountVolume()

        box.mountVolume(password(), HiddenPassword)
        verify(not File.exists(secret), "the outer mount must not expose hidden entries")
        let ordinary = Path.combine(driveRoot(box.mountPoint), "ordinary.bin")
        var stream   = File.open(ordinary, .CreateNew, .ReadWrite, .Read)
        var chunk    = createPayload(1024 * 1024)
        var stopped  = false
        var written  = 0_u64
        for _ in 64
        {
            discard catch stream.writeAllAt(written, chunk.toSlice())
            {
                stopped = true
                break
            }

            written += chunk.count
        }

        stream.close()
        verify(written > 0 and stopped and box.mounted!.volume.file.protectionTriggered, "ordinary Windows writes must succeed until hidden protection stops them")
        trace("HIDDEN: unmount protected write collision")

        // A write collision can leave dirty Windows cache pages that cannot be flushed.
        // This scenario deliberately invalidates them before checking the hidden data.
        let protectedMount = unwrap box.mounted
        discard catch protectedMount.close(force: true)
        verify(not protectedMount.volumeOpen, "forced collision cleanup must close the volume even when its final commit fails")
        box.unmountVolume()
        box.mountVolume(HiddenPassword)
        verify(File.readAllText(secret) == "hidden integration bytes", "hidden data must survive a protected outer write collision")
        trace("HIDDEN: unmount hidden read")
        box.unmountVolume()
        box.mountVolume(password())
        verify(box.mounted.volume.file.protectedEnd == 0, "protection must be opt-in on every ordinary mount")
        box.unmountVolume()
        box.closeSandbox()
    }

    // Read the identity through the shipped DLL, which also catches WinFsp truncating it.
    func stagedRuntimeIdentity(path: string)->String fail
    {
        let module = WinFsp.loadLibrary(path)
        try verify(module != null, "Windows must load each staged WinFsp runtime")
        defer discard FreeLibrary(module)
        let address = GetProcAddress(module, ("FspSxsIdent").buffer)
        try verify(address != null, "WinFsp must expose its active SxS identity")
        let readIdentity = cast(FspSxsIdentFn, unwrap address)
        let identity     = readIdentity()
        var count        = 0_u64
        while count < 32 and identity[count]
        {
            count += 1
        }

        return Utf8.fromUtf16(Swag.makeSlice(identity, count))
    }

    #[Swag.Propagate]
    func verifyRuntimeIsolation() fail
    {
        defer WinFsp.g_WinFsp.runtimeRoot.clear()
        let first     = WinFsp.stagePortableWinFsp()
        let firstRoot = WinFsp.g_WinFsp.runtimeRoot
        defer WinFsp.removeRuntimeTree(firstRoot)
        let second     = WinFsp.stagePortableWinFsp()
        let secondRoot = WinFsp.g_WinFsp.runtimeRoot
        defer WinFsp.removeRuntimeTree(secondRoot)

        let firstIdentity  = stagedRuntimeIdentity(first)
        let secondIdentity = stagedRuntimeIdentity(second)
        let expectedFirst  = File.readAllText(Path.combine(unwrap Path.directoryName(first), "winfsp.sxs"))
        let expectedSecond = File.readAllText(Path.combine(unwrap Path.directoryName(second), "winfsp.sxs"))
        verify(firstIdentity == expectedFirst and secondIdentity == expectedSecond, "WinFsp must read the complete staged identities")
        verify(firstIdentity.startsWith("swagvault-") and secondIdentity.startsWith("swagvault-"), "each runtime identity must belong to Swag Vault")
        verify(firstIdentity != secondIdentity, "independent guardians must never share a driver registration")
    }

    // The Windows file cache must not keep a closed file busy in Vault.
    #[Swag.Propagate]
    func runMappedFileUnmount(box: *Sandbox) fail
    {
        let root = driveRoot(box.mountPoint)
        let path = Path.combine(root, "cached-before-unmount.txt")
        let text = "The application closed this file before unmounting."
        File.writeAllText(path, text)
        var file   = File.MappedFile.open(path)
        var region = file.mapAll()
        verify(Slice.equals(region.bytes(), cast([..] const u8, text)), "Windows must read the mapped file")
        file.close()
        var busy: Swag.Error
        catch box.unmountVolume() into busy
        verify(isBusyError(busy.value()), "ordinary unmount must still refuse an active mapped file")
        region.close()

        box.unmountVolume()
        verify(not Directory.exists(root), "ordinary unmount must remove the drive after cached I/O")
        box.mountVolume(password())
        verify(File.readAllText(path) == text, "ordinary unmount must preserve the cached file")
        File.delete(path)
    }

    // Busy is a refusal, while explicit force invalidates live native handles and releases keys.
    #[Swag.Propagate]
    func runUnmountContract(box: *Sandbox) fail
    {
        let path = Path.combine(driveRoot(box.mountPoint), "resident-busy.txt")
        File.writeAllText(path, "retained after refusal")
        var opened  = File.open(path, .Open, .ReadWrite, .ReadWrite)
        let mounted = unwrap box.mounted
        var error: Swag.Error
        catch mounted.close() into error
        verify(isBusyError(error.value()), "ordinary unmount must report an open native file as busy")
        verify(mounted.volumeOpen and mounted.mount.fileSystem != null, "busy unmount must retain the filesystem and its keys")
        var buffer: [22] u8
        verify(opened.readExact(buffer), "a file must remain readable after refused unmount")
        verify(Slice.equals(buffer, cast([..] const u8, "retained after refusal")), "busy unmount must preserve file contents")
        opened.flush()
        mounted.close(force: true)
        verify(not mounted.volumeOpen and mounted.mount.fileSystem == null, "force must stop callbacks before closing the volume")
        verify(not Directory.exists(driveRoot(box.mountPoint)), "force must remove the exposed drive")
        var flushError: Swag.Error
        catch opened.flush() into flushError
        verify(flushError.value() != null, "an invalidated native file handle must reject a flush")
        opened.close()
        box.unmountVolume()
        box.mountVolume(password())
        verify(File.readAllText(path) == "retained after refusal", "force must commit writes already accepted by the filesystem")
    }

    #[Swag.Propagate]
    func verifyAutomaticMount(host: *Testing.HeadlessHost, window: *MainWindow, path: string) fail
    {
        let timer = window.automaticMountTimer
        verify(timer != null, "opening a vault must schedule automatic mounting")
        host.fireTimer(timer)
        verify(window.operation.kind == .CheckEmptyAccess, "opening a vault must check empty access")
        window.finishOperation()
        verify(window.operation.kind == .Mount, "opening an unprotected vault must start mounting automatically")
        host.clickModalButtonWhenShown(Dialog.BtnOk)
        window.finishOperation()
        verify(window.isMounted(path), "opening an unprotected vault must publish a drive")
        let drive = unwrap window.mountedDrives.find(path)
        verify(Directory.exists(driveRoot(drive.drive)), "the automatically mounted drive must be visible to Windows")

        window.unmountVault(path)
        window.finishOperation()
        verify(not window.isMounted(path), "the automatically mounted drive must unmount normally")
    }

    #[Swag.Propagate]
    func runAutomaticMounts(box: *Sandbox) fail
    {
        let path   = Path.combine(box.root, "launch without access.vault")
        var volume = Volume.create(path, "", MinimumSize)
        volume.close()

        var host: Testing.HeadlessHost
        host.setup(cast(f32, MainWindow.MinWidth), cast(f32, MainWindow.MinHeight))
        host.bindApplication(ref g_App)
        registerAppStrings(ref g_App.resources)
        g_App.setStatePath(Path.combine(box.root, "launch-settings.scc"))
        let window = MainWindow.create(ref host.surfaceWnd)
        window.preferPortableWinFsp = true

        window.queueAutomaticMount(path)
        verifyAutomaticMount(ref host, window, path)

        let effect = host.dropFilesOnWnd(window, [path.toString()])
        verify(effect == .Copy, "the window must accept a dropped vault")
        verifyAutomaticMount(ref host, window, path)

        host.acceptModalFileDialog(path)
        verify(window.runCommand(VaultCommands.OpenFile) and host.autoHandled, "the open command must accept the selected vault")
        verifyAutomaticMount(ref host, window, path)

        window.privacyMode = false
        window.addVault(path)
        window.refreshVaults()
        host.clickWnd(unwrap window.list.rowOf(path))
        verifyAutomaticMount(ref host, window, path)
    }

    #[Swag.Propagate]
    func runInSandbox(box: *Sandbox)->u32 fail
    {
        g_CheckCount = 0
        verify(not WinFsp.isElevated(), "the filesystem host must use the normal Explorer security context")
        verifyRuntimeIsolation()
        runAutomaticMounts(box)
        Console.println("Swag Vault integration sandbox: ", box.root)
        Console.println("Using temporary drive: ", box.mountPoint)
        trace(Format.toString("SANDBOX: %", box.root))
        trace(Format.toString("DRIVE: %", box.mountPoint))

        var payload = createPayload(512 * 1024 + 37)
        File.writeAllBytes(box.source, payload.toSlice())
        verify(File.exists(box.source), "the external source file must exist")

        Console.println("Creating encrypted fixed-size container...")
        trace("STAGE: create container")
        var created      = Volume.create(box.container, password(), ContainerSize)
        let physicalSize = created.physicalSize
        verify(created.containerSize == ContainerSize, "the container must keep its requested logical capacity")
        verify(physicalSize > ContainerSize, "the container must camouflage its logical capacity on disk")
        created.close()
        verify(File.exists(box.container), "the encrypted container must be created")
        var raw     = File.open(box.container, .Open, .ReadWrite, .Read)
        let rawSize = raw.size()
        raw.close()
        verify(rawSize == physicalSize, "the container file must keep its authenticated physical size")

        Console.println("Mounting and exercising live Windows file I/O...")
        trace("STAGE: first mount")
        box.mountVolume(password())
        trace("STAGE: first mount complete")
        trace("STAGE: ordinary unmount after closing a mapped file")
        runMappedFileUnmount(box)
        verify(Directory.exists(driveRoot(box.mountPoint)), "the mounted drive must be visible to Windows")
        let mountedRoot      = driveRoot(box.mountPoint)
        let visibilityMarker = Path.combine(mountedRoot, "external-process-visible.txt")

        // Separate argument values preserve the marker path without manual quoting.
        let probeArguments = [VisibilityProbeArgument, visibilityMarker.toString()]
        let executablePath = Env.Process.currentExecutablePath()
        var probe          = Env.startProcess(executablePath, probeArguments)
        let probeExitCode  = probe.waitForExit()
        verify(probeExitCode == 0, "the visibility probe must exit without reporting a failure")
        verify(File.exists(visibilityMarker) and File.readAllText(visibilityMarker) == "VISIBLE", "an independent non-elevated process must see the mounted drive")
        runPrivacyScenarios(box, visibilityMarker)
        let batchNames = runFilesystemScenarios(box, payload.toSlice())
        trace("STAGE: live filesystem scenarios complete")
        trace("STAGE: ordinary and forced unmount contract")
        runUnmountContract(box)

        Console.println("Unmounting, rejecting a wrong password, and remounting...")
        trace("STAGE: persistence scenarios")
        runPersistenceScenarios(box, payload.toSlice(), batchNames.toSlice())
        trace("STAGE: persistence scenarios complete")
        Console.println("Checking hidden-volume mounts and optional write protection...")
        runHiddenScenarios()
        box.closeSandbox()
        trace("STAGE: sandbox removed")
        return g_CheckCount
    }

    func run()->bool
    {
        g_Failure.clear()
        var box = catch Sandbox.create() as e
        {
            g_Failure = errorMessage(e)
            return false
        }

        discard catch runInSandbox(ref box) as e
        {
            g_Failure = errorMessage(e)
            trace(Format.toString("FAIL-EARLY: %", g_Failure))
            return false
        }

        return true
    }

    func errorMessage(err: maybe any)->String
    {
        switch err
        {
        case HarnessError as error:     return error.message orelse "Swag Vault integration error."
        case Error as error:            return Format.toString("Swag Vault error %", cast(u32, error.kind))
        case Swag.SystemError as error: return error.message orelse "Windows integration error."
        }

        return Errors.message(err)
    }

    func runAndExit()
    {
        let running = "RUNNING\n"
        discard catch File.writeAllText(resultPath(), running)
        let passed = run()
        let report = passed ? Format.toString("PASS: % end-to-end checks completed successfully.", g_CheckCount) : Format.toString("FAIL: %", g_Failure)
        trace(report)
        Console.println(report)
        Env.exit(passed ? 0 : 1)
    }
}
