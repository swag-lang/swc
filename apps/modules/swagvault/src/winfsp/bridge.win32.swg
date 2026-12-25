#global if Core.WINDOWS

using Core, Win32

namespace WinFsp
{
    // What a mounted file system carries: the volume it serves, and the security given to nodes
    // that store none.
    struct NativeMountContext
    {
        late volume:     *Volume
        defaultSecurity: maybe *void
        activity:        MountActivity
    }

    // The directory buffer `emitFspDir` appends entries to.
    struct FspEmitContext
    {
        buffer:      maybe *void
        length:      u32
        transferred: *u32
    }

    // The context and volume WinFsp hands back with every request.
    func mountContext(fileSystem: *FspFileSystem)->*NativeMountContext
        => cast(*NativeMountContext, unwrap fileSystem.userContext)

    func mountedVolume(fileSystem: *FspFileSystem)->*Volume
        => mountContext(fileSystem).volume

    // A file context is the node id itself, so there is nothing to allocate or release.
    func idFromContext(context: maybe *void)->u64 => cast(u64, context)
    func contextFromId(nodeId: u64)->maybe *void  => cast(maybe *void, nodeId)

    // Converts a zero-terminated UTF-16 string from WinFsp; null gives an empty string.
    func stringFromWide(value: maybe [*] u16)->String
    {
        if not value
        {
            return ""
        }

        return Utf8.fromUtf16(Swag.makeSlice(value, Utf16.lengthZeroTerminated(value)))
    }

    // Copies the security descriptor of a node, or the default one when it stores none, and
    // reports the size needed when the buffer is too short.
    func copySecurity(fileSystem: *FspFileSystem, nodeId: u64, security: maybe *void, securitySize: *u64)->s32
    {
        let context = mountContext(fileSystem)
        context.volume.accessLock.lockShared()
        defer context.volume.accessLock.unlockShared()
        let node = context.volume.nodeById(nodeId)
        if not node
        {
            return StatusObjectNameNotFound
        }

        let available = deref securitySize
        let stored    = node.security.toSlice()
        if stored.count
        {
            deref securitySize = stored.count
            if security and available < stored.count
            {
                return StatusBufferOverflow
            }

            if security
            {
                Swag.memcpy(security, stored.buffer, stored.count)
            }

            return StatusSuccess
        }

        let required = cast(u64, GetSecurityDescriptorLength(context.defaultSecurity))
        deref securitySize = required
        if security and available < required
        {
            return StatusBufferOverflow
        }

        if security and required
        {
            Swag.memcpy(security, unwrap context.defaultSecurity, required)
        }

        return StatusSuccess
    }

    // The WinFsp entry points, in the order of `makeInterface`. Each one converts the native
    // arguments, UTF-16 paths and file contexts holding node ids, and forwards to the matching
    // `callback*` function, which works in UTF-8 and is tested without the driver.
    #[Swag.CallingConvention(.C)]
    func fspGetVolumeInfo(fileSystem: *FspFileSystem, info: *FspVolumeInfo)->s32
    {
        var label: [128] u8
        let status = callbackGetVolumeInfo(mountedVolume(fileSystem), ref info.totalSize, ref info.freeSize, label.buffer, cast(u32, label.count))
        if status != StatusSuccess
        {
            return status
        }

        let label16 = Utf16.fromUtf8(cString(label.buffer))
        let count   = Math.min(label16.count, cast(u64, info.volumeLabel.count))
        if count
        {
            Swag.memcpy(info.volumeLabel.buffer, label16.storage(), count * #sizeof(u16))
        }

        info.volumeLabelLength = cast(u16, (count * #sizeof(u16)))
        return StatusSuccess
    }

    #[Swag.CallingConvention(.C)]
    func fspSetVolumeLabel(fileSystem: *FspFileSystem, label: maybe [*] u16, info: *FspVolumeInfo)->s32
    {
        let value  = stringFromWide(label)
        let status = callbackSetVolumeLabel(mountedVolume(fileSystem), value.buffer)
        return status == StatusSuccess ? fspGetVolumeInfo(fileSystem, info) : status
    }

    // Answers the access check made before an open: the attributes and security of `path`.
    #[Swag.CallingConvention(.C)]
    func fspGetSecurityByName(fileSystem: *FspFileSystem, path: maybe [*] u16, attributes: maybe *u32, security: maybe *void, securitySize: maybe *u64)->s32
    {
        let value  = stringFromWide(path)
        var nodeId: u64
        var info:   FileInfo
        let status = callbackLookup(mountedVolume(fileSystem), value.buffer, ref nodeId, ref info)
        if status != StatusSuccess
        {
            return status
        }

        if attributes
        {
            deref attributes = info.fileAttributes
        }

        return securitySize ? copySecurity(fileSystem, nodeId, security, securitySize) : StatusSuccess
    }

    // If the normalized name is unset, WinFsp reports an uppercase path to Windows.
    private func writeNormalizedPath(openInfo: *FspOpenFileInfo, requested: maybe [*] u16, stored: string)
    {
        let buffer = openInfo.normalizedName
        if not buffer or not requested
        {
            return
        }

        let name  = Utf16.fromUtf8(stored)
        let bytes = name.count * #sizeof(u16)
        if bytes > openInfo.normalizedNameSize
        {
            return
        }

        // WinFsp only accepts case differences. Vault also resolves aliases such as paths
        // with forward slashes, which Windows cannot accept as a normalized name.
        if CompareStringOrdinal(requested, -1, name.storage(), cast(s32, name.count), TRUE) != CSTR_EQUAL
        {
            return
        }

        Swag.memcpy(buffer, name.storage(), bytes)
        openInfo.normalizedNameSize = cast(u16, bytes)
    }

    // Creates the node; bit 0 of `createOptions`, `FILE_DIRECTORY_FILE`, asks for a directory.
    #[Swag.CallingConvention(.C)]
    func fspCreate(fileSystem: *FspFileSystem, path: maybe [*] u16, createOptions, _, attributes: u32, security: maybe *void, allocationSize: u64, fileContext: *maybe *void, info: *FspOpenFileInfo)->s32
    {
        let activity = ref mountContext(fileSystem).activity
        activity.mutex.lock()
        defer activity.mutex.unlock()
        if activity.stopping
        {
            return StatusAccessDenied
        }

        let value        = stringFromWide(path)
        let mounted      = mountedVolume(fileSystem)
        let directory    = cast(u8, ((createOptions & 1) != 0 ? 1 : 0))
        let securitySize = security ? GetSecurityDescriptorLength(security) : 0
        var nodeId:         u64
        var normalizedPath: String
        let status       = callbackCreate(mounted, value.buffer, directory, attributes, allocationSize, security, securitySize, ref nodeId, ref info.fileInfo, ref normalizedPath)
        if status == StatusSuccess
        {
            writeNormalizedPath(info, path, normalizedPath)
            deref fileContext = contextFromId(nodeId)
            activity.handles  += 1
        }

        return status
    }

    #[Swag.CallingConvention(.C)]
    func fspOpen(fileSystem: *FspFileSystem, path: maybe [*] u16, _, _: u32, fileContext: *maybe *void, info: *FspOpenFileInfo)->s32
    {
        let activity = ref mountContext(fileSystem).activity
        activity.mutex.lock()
        defer activity.mutex.unlock()
        if activity.stopping
        {
            return StatusAccessDenied
        }

        let value  = stringFromWide(path)
        var nodeId:         u64
        var normalizedPath: String
        let status = callbackLookup(mountedVolume(fileSystem), value.buffer, ref nodeId, ref info.fileInfo, ref normalizedPath)
        if status == StatusSuccess
        {
            writeNormalizedPath(info, path, normalizedPath)
            deref fileContext = contextFromId(nodeId)
            activity.handles  += 1
        }

        return status
    }

    #[Swag.CallingConvention(.C)]
    func fspOverwrite(fileSystem: *FspFileSystem, fileContext: maybe *void, attributes: u32, replaceAttributes: u8, allocationSize: u64, info: *FileInfo)->s32
        => callbackOverwrite(mountedVolume(fileSystem), idFromContext(fileContext), attributes, replaceAttributes, allocationSize, info)

    #[Swag.CallingConvention(.C)]
    func fspCleanup(fileSystem: *FspFileSystem, fileContext: maybe *void, _: maybe [*] u16, flags: u32)
    {
        callbackCleanup(mountedVolume(fileSystem), idFromContext(fileContext), flags)
    }

    // Keep cached and mapped files busy until the driver's final close, after cleanup.
    #[Swag.CallingConvention(.C)]
    func fspClose(fileSystem: *FspFileSystem, _: maybe *void)
    {
        mountContext(fileSystem).activity.release()
    }

    #[Swag.CallingConvention(.C)]
    func fspRead(fileSystem: *FspFileSystem, fileContext: maybe *void, buffer: maybe *void, offset: u64, length: u32, transferred: *u32)->s32
        => callbackRead(mountedVolume(fileSystem), idFromContext(fileContext), buffer, offset, length, transferred)

    #[Swag.CallingConvention(.C)]
    func fspWrite(fileSystem: *FspFileSystem, fileContext: maybe *void, buffer: maybe *void, offset: u64, length: u32, writeToEnd, constrained: u8, transferred: *u32, info: *FileInfo)->s32
        => callbackWrite(mountedVolume(fileSystem), idFromContext(fileContext), buffer, offset, length, writeToEnd, constrained, transferred, info)

    // WinFsp passes no information when it flushes the whole volume.
    #[Swag.CallingConvention(.C)]
    func fspFlush(fileSystem: *FspFileSystem, fileContext: maybe *void, info: maybe *FileInfo)->s32
    {
        var scratch: FileInfo
        return callbackFlush(mountedVolume(fileSystem), idFromContext(fileContext), info ? info : ref scratch)
    }

    #[Swag.CallingConvention(.C)]
    func fspGetFileInfo(fileSystem: *FspFileSystem, fileContext: maybe *void, info: *FileInfo)->s32
        => callbackGetFileInfo(mountedVolume(fileSystem), idFromContext(fileContext), info)

    #[Swag.CallingConvention(.C)]
    func fspSetBasicInfo(fileSystem: *FspFileSystem, fileContext: maybe *void, attributes: u32, creationTime, lastAccessTime, lastWriteTime, changeTime: u64, info: *FileInfo)->s32
        => callbackSetBasicInfo(mountedVolume(fileSystem), idFromContext(fileContext), attributes, creationTime, lastAccessTime, lastWriteTime, changeTime, info)

    #[Swag.CallingConvention(.C)]
    func fspSetFileSize(fileSystem: *FspFileSystem, fileContext: maybe *void, newSize: u64, setAllocationSize: u8, info: *FileInfo)->s32
        => callbackSetFileSize(mountedVolume(fileSystem), idFromContext(fileContext), newSize, setAllocationSize, info)

    #[Swag.CallingConvention(.C)]
    func fspCanDelete(fileSystem: *FspFileSystem, fileContext: maybe *void, _: maybe [*] u16)->s32
        => callbackCanDelete(mountedVolume(fileSystem), idFromContext(fileContext))

    #[Swag.CallingConvention(.C)]
    func fspRename(fileSystem: *FspFileSystem, fileContext: maybe *void, oldPath, newPath: maybe [*] u16, replace: u8)->s32
    {
        let oldValue = stringFromWide(oldPath)
        let newValue = stringFromWide(newPath)
        return callbackRename(mountedVolume(fileSystem), idFromContext(fileContext), oldValue.buffer, newValue.buffer, replace)
    }

    #[Swag.CallingConvention(.C)]
    func fspGetSecurity(fileSystem: *FspFileSystem, fileContext: maybe *void, security: maybe *void, securitySize: *u64)->s32
        => copySecurity(fileSystem, idFromContext(fileContext), security, securitySize)

    // Applies a security change to the descriptor of a node, starting from the default one when it
    // stores none.
    #[Swag.CallingConvention(.C)]
    func fspSetSecurity(fileSystem: *FspFileSystem, fileContext: maybe *void, information: u32, modification: maybe *void)->s32
    {
        let context = mountContext(fileSystem)
        let nodeId  = idFromContext(fileContext)
        var stored: Array!{u8}
        scope
        {
            context.volume.accessLock.lockShared()
            defer context.volume.accessLock.unlockShared()
            let node = context.volume.nodeById(nodeId)
            if not node
            {
                return StatusObjectNameNotFound
            }

            stored.add(node.security.toSlice())
        }

        let input  = stored.count ? cast(maybe *const void, stored.buffer) : context.defaultSecurity
        var updated: maybe *void
        let status = (g_WinFsp.setSecurityDescriptor)(input, information, modification, ref updated)
        if status != StatusSuccess
        {
            return status
        }

        let size   = GetSecurityDescriptorLength(updated)
        let result = callbackSetSecurity(context.volume, nodeId, updated, size)
        (g_WinFsp.deleteSecurityDescriptor)(updated, g_WinFsp.setSecurityAddress)
        return result
    }

    // Writes an entry into storage sized for the header and its trailing name.
    func writeFspDirInfo(dirInfo: *FspDirInfo, info: *const FileInfo, name: [..] const u16)
    {
        let nameBytes = name.count * #sizeof(u16)
        dirInfo.size     = cast(u16, #sizeof(FspDirInfo) + nameBytes)
        dirInfo.fileInfo = deref info
        if nameBytes
        {
            let nameBuffer = cast([*] u8, dirInfo) + #sizeof(FspDirInfo)
            Swag.memcpy(nameBuffer, name.buffer, nameBytes)
        }
    }

    // Appends one entry to the WinFsp directory buffer; 0 once it is full.
    func emitFspDir(emitContext: maybe *void, name: maybe [*] const u8, info: *const FileInfo)->u8
    {
        let context = cast(*FspEmitContext, unwrap emitContext)
        let name16  = Utf16.fromUtf8(cString(name))
        let bytes   = #sizeof(FspDirInfo) + name16.count * #sizeof(u16)
        if bytes > Swag.U16.Max
        {
            return 0
        }

        var storage: Array!{u8}
        storage.resize(bytes)
        Swag.memset(storage.storage(), 0, bytes)
        let dirInfo = cast(*FspDirInfo, storage.storage())
        writeFspDirInfo(dirInfo, info, name16.toSlice())

        return (g_WinFsp.addDirInfo)(dirInfo, context.buffer, context.length, context.transferred)
    }

    // Lists a directory into `buffer`, and marks its end once every entry fit.
    #[Swag.CallingConvention(.C)]
    func fspReadDirectory(fileSystem: *FspFileSystem, fileContext: maybe *void, _, marker: maybe [*] u16, buffer: maybe *void, length: u32, transferred: *u32)->s32
    {
        let markerValue = stringFromWide(marker)
        var context     = FspEmitContext{buffer: buffer, length: length, transferred: transferred}
        var complete: u8
        let status      = callbackReadDirectory(mountedVolume(fileSystem), idFromContext(fileContext), markerValue.buffer, ref emitFspDir, ref context, ref complete)
        if status == StatusSuccess and complete
        {
            discard (g_WinFsp.addDirInfo)(null, buffer, length, transferred)
        }

        return status
    }

    // Reports one entry of a directory by name, in the WinFsp layout.
    #[Swag.CallingConvention(.C)]
    func fspGetDirInfoByName(fileSystem: *FspFileSystem, fileContext: maybe *void, name: maybe [*] u16, dirInfo: *FspDirInfo)->s32
    {
        let value  = stringFromWide(name)
        var info:       FileInfo
        var storedName: String
        let status = callbackGetDirInfoByName(mountedVolume(fileSystem), idFromContext(fileContext), value.buffer, ref info, ref storedName)
        if status != StatusSuccess
        {
            return status
        }

        let name16 = Utf16.fromUtf8(storedName)
        if name16.count > FspDirInfoNameCapacity
        {
            return StatusInvalidParameter
        }

        writeFspDirInfo(dirInfo, ref info, name16.toSlice())
        return StatusSuccess
    }

    // This is the final callback, even when the driver stops without delivering every Close.
    #[Swag.CallingConvention(.C)]
    func fspDispatcherStopped(fileSystem: *FspFileSystem, _: u8)
    {
        let activity = ref mountContext(fileSystem).activity
        activity.mutex.lock()
        defer activity.mutex.unlock()
        activity.stopping = true
        activity.handles  = 0
        activity.released.wakeAll()
    }

    // Builds the dispatch table WinFsp calls for every filesystem request.
    //
    // Slots left null are operations WinFsp treats as unsupported, which is the
    // intended answer for the ones Swag Vault does not implement.
    func makeInterface()->FspInterface
    {
        with var result: #returntype
        {
            .getVolumeInfo     = ref fspGetVolumeInfo
            .setVolumeLabel    = ref fspSetVolumeLabel
            .getSecurityByName = ref fspGetSecurityByName
            .create            = ref fspCreate
            .open              = ref fspOpen
            .overwrite         = ref fspOverwrite
            .cleanup           = ref fspCleanup
            .close             = ref fspClose
            .read              = ref fspRead
            .write             = ref fspWrite
            .flush             = ref fspFlush
            .getFileInfo       = ref fspGetFileInfo
            .setBasicInfo      = ref fspSetBasicInfo
            .setFileSize       = ref fspSetFileSize
            .canDelete         = ref fspCanDelete
            .rename            = ref fspRename
            .getSecurity       = ref fspGetSecurity
            .setSecurity       = ref fspSetSecurity
            .readDirectory     = ref fspReadDirectory
            .getDirInfoByName  = ref fspGetDirInfoByName
            .dispatcherStopped = ref fspDispatcherStopped
        }

        return result
    }

    var g_FspInterface:      FspInterface
    var g_FspInterfaceReady: bool
}
