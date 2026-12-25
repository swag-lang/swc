#global if Core.WINDOWS

using Core, Win32

namespace WinFsp
{
    alias NativeHandle = HANDLE
    alias NativeModule = HMODULE

    const InvalidHandle = cast(NativeHandle, cast #bit (u64, -1_s64))
    const GenericWrite  = 0x40000000_u32
    const ShareRead     = 0x00000001_u32
    const NormalFile    = 0x00000080_u32

    const WinFspDllName          = "winfsp-x64.dll"
    const WinFspDriverName       = "winfsp-x64.sys"
    const WinFspSxsName          = "swagvault"
    const WinFspNetName          = "WinFsp.Net"
    const WinFspGuardianArgument = "--winfsp-guardian"
    const WaitInfinite           = 0xFFFFFFFF_u32
    const ProcessSynchronize     = 0x00100000_u32
    const SddlRevisionOne        = 1_u32
    const MoveDelayUntilReboot   = 0x00000004_u32
    const FspDirInfoNameCapacity = 255     // UTF-16 units in WinFsp's GetDirInfoByName buffer.

    // The WinFsp structures Swag Vault exchanges with the runtime, laid out as the C headers
    // declare them; the assertions below pin the sizes and offsets the driver relies on.
    struct FspVolumeParams
    {
        version:                  u16
        sectorSize:               u16
        sectorsPerAllocationUnit: u16
        maxComponentLength:       u16
        volumeCreationTime:       u64
        volumeSerialNumber:       u32
        transactTimeout:          u32
        irpTimeout:               u32
        irpCapacity:              u32
        fileInfoTimeout:          u32
        flags:                    u32
        prefix:                   [192] u16
        fileSystemName:           [16] u16
        additionalFlags:          u32
        volumeInfoTimeout:        u32
        dirInfoTimeout:           u32
        securityTimeout:          u32
        streamInfoTimeout:        u32
        eaTimeout:                u32
        fsextControlCode:         u32
        reserved32:               [1] u32
        reserved64:               [2] u64
    }

    struct FspVolumeInfo
    {
        totalSize:         u64
        freeSize:          u64
        volumeLabelLength: u16
        volumeLabel:       [32] u16
    }

    // WinFsp passes the address of the initial FileInfo member to Create and Open.
    struct FspOpenFileInfo
    {
        fileInfo:           FileInfo
        normalizedName:     maybe [*] u16
        normalizedNameSize: u16
    }

    // The UTF-16 name immediately follows this header in the caller's buffer.
    struct FspDirInfo
    {
        size:             u16
        alignmentPadding: [6] u8
        fileInfo:         FileInfo
        padding:          [24] u8
    }

    struct FspFileSystem
    {
        version:          u16
        alignmentPadding: [6] u8
        userContext:      maybe *void
    }

    #assert(#sizeof(FspVolumeParams) == 504)
    #assert(#sizeof(FspVolumeInfo) == 88)
    #assert(#sizeof(FileInfo) == 72)
    #assert(#offsetof(FspOpenFileInfo.fileInfo) == 0)
    #assert(#offsetof(FspOpenFileInfo.normalizedName) == 72)
    #assert(#offsetof(FspOpenFileInfo.normalizedNameSize) == 80)
    #assert(#sizeof(FspDirInfo) == 104)
    #assert(#offsetof(FspFileSystem.userContext) == 8)

    #[Swag.CallingConvention(.C)]
    alias FspGetVolumeInfoFn     = func(*FspFileSystem, *FspVolumeInfo)->s32
    #[Swag.CallingConvention(.C)]
    alias FspSetVolumeLabelFn    = func(*FspFileSystem, maybe [*] u16, *FspVolumeInfo)->s32
    #[Swag.CallingConvention(.C)]
    alias FspGetSecurityByNameFn = func(*FspFileSystem, maybe [*] u16, maybe *u32, maybe *void, maybe *u64)->s32
    #[Swag.CallingConvention(.C)]
    alias FspCreateFn            = func(*FspFileSystem, maybe [*] u16, u32, u32, u32, maybe *void, u64, *maybe *void, *FspOpenFileInfo)->s32
    #[Swag.CallingConvention(.C)]
    alias FspOpenFn              = func(*FspFileSystem, maybe [*] u16, u32, u32, *maybe *void, *FspOpenFileInfo)->s32
    #[Swag.CallingConvention(.C)]
    alias FspOverwriteFn         = func(*FspFileSystem, maybe *void, u32, u8, u64, *FileInfo)->s32
    #[Swag.CallingConvention(.C)]
    alias FspCleanupFn           = func(*FspFileSystem, maybe *void, maybe [*] u16, u32)
    #[Swag.CallingConvention(.C)]
    alias FspCloseFn             = func(*FspFileSystem, maybe *void)
    #[Swag.CallingConvention(.C)]
    alias FspReadFn              = func(*FspFileSystem, maybe *void, maybe *void, u64, u32, *u32)->s32
    #[Swag.CallingConvention(.C)]
    alias FspWriteFn             = func(*FspFileSystem, maybe *void, maybe *void, u64, u32, u8, u8, *u32, *FileInfo)->s32
    #[Swag.CallingConvention(.C)]
    alias FspFlushFn             = func(*FspFileSystem, maybe *void, maybe *FileInfo)->s32
    #[Swag.CallingConvention(.C)]
    alias FspGetFileInfoFn       = func(*FspFileSystem, maybe *void, *FileInfo)->s32
    #[Swag.CallingConvention(.C)]
    alias FspSetBasicInfoFn      = func(*FspFileSystem, maybe *void, u32, u64, u64, u64, u64, *FileInfo)->s32
    #[Swag.CallingConvention(.C)]
    alias FspSetFileSizeFn       = func(*FspFileSystem, maybe *void, u64, u8, *FileInfo)->s32
    #[Swag.CallingConvention(.C)]
    alias FspCanDeleteFn         = func(*FspFileSystem, maybe *void, maybe [*] u16)->s32
    #[Swag.CallingConvention(.C)]
    alias FspRenameFn            = func(*FspFileSystem, maybe *void, maybe [*] u16, maybe [*] u16, u8)->s32
    #[Swag.CallingConvention(.C)]
    alias FspGetSecurityFn       = func(*FspFileSystem, maybe *void, maybe *void, *u64)->s32
    #[Swag.CallingConvention(.C)]
    alias FspSetSecurityFn       = func(*FspFileSystem, maybe *void, u32, maybe *void)->s32
    #[Swag.CallingConvention(.C)]
    alias FspReadDirectoryFn     = func(*FspFileSystem, maybe *void, maybe [*] u16, maybe [*] u16, maybe *void, u32, *u32)->s32
    #[Swag.CallingConvention(.C)]
    alias FspGetDirInfoByNameFn  = func(*FspFileSystem, maybe *void, maybe [*] u16, *FspDirInfo)->s32

    #[Swag.CallingConvention(.C)]
    alias FspDispatcherStoppedFn = func(*FspFileSystem, u8)

    // The dispatch table WinFsp calls back through. Every slot starts null and receives its
    // operation while the table is built, which is also how an unimplemented operation stays
    // null and reads as unsupported.
    struct FspInterface
    {
        late
        {
            getVolumeInfo:     FspGetVolumeInfoFn
            setVolumeLabel:    FspSetVolumeLabelFn
            getSecurityByName: FspGetSecurityByNameFn
            create:            FspCreateFn
            open:              FspOpenFn
            overwrite:         FspOverwriteFn
            cleanup:           FspCleanupFn
            close:             FspCloseFn
            read:              FspReadFn
            write:             FspWriteFn
            flush:             FspFlushFn
            getFileInfo:       FspGetFileInfoFn
            setBasicInfo:      FspSetBasicInfoFn
            setFileSize:       FspSetFileSizeFn
            canDelete:         FspCanDeleteFn
            rename:            FspRenameFn
            getSecurity:       FspGetSecurityFn
            setSecurity:       FspSetSecurityFn
            readDirectory:     FspReadDirectoryFn
        }

        unused19To23: [5] maybe *const void

        late getDirInfoByName: FspGetDirInfoByNameFn

        unused25To31: [7] maybe *const void
        late dispatcherStopped: FspDispatcherStoppedFn
        reserved:     [31] maybe *const void
    }

    #assert(#sizeof(FspInterface) == 64 * #sizeof(maybe *void))
    #assert(#offsetof(FspInterface.getDirInfoByName) == 24 * #sizeof(maybe *void))
    #assert(#offsetof(FspInterface.dispatcherStopped) == 32 * #sizeof(maybe *void))

    #[Swag.CallingConvention(.C)]
    alias FspFileSystemCreateFn           = func(maybe [*] const u16, *const FspVolumeParams, *const FspInterface, *maybe *FspFileSystem)->s32
    #[Swag.CallingConvention(.C)]
    alias FspFileSystemDeleteFn           = func(*FspFileSystem)
    #[Swag.CallingConvention(.C)]
    alias FspFileSystemSetMountPointFn    = func(*FspFileSystem, maybe [*] const u16)->s32
    #[Swag.CallingConvention(.C)]
    alias FspFileSystemRemoveMountPointFn = func(*FspFileSystem)
    #[Swag.CallingConvention(.C)]
    alias FspFileSystemStartDispatcherFn  = func(*FspFileSystem, u32)->s32
    #[Swag.CallingConvention(.C)]
    alias FspFileSystemStopDispatcherFn   = func(*FspFileSystem)
    #[Swag.CallingConvention(.C)]
    alias FspFileSystemAddDirInfoFn       = func(maybe *FspDirInfo, maybe *void, u32, *u32)->u8
    #[Swag.CallingConvention(.C)]
    alias FspFileSystemSetGuardFn         = func(*FspFileSystem, s32)
    #[Swag.CallingConvention(.C)]
    alias FspSetSecurityDescriptorFn      = func(maybe *const void, u32, maybe *void, *maybe *void)->s32
    #[Swag.CallingConvention(.C)]
    alias FspDeleteSecurityDescriptorFn   = func(maybe *void, maybe *const void)
    #[Swag.CallingConvention(.C)]
    alias WinFspRegistrationFn            = func()->s32
    #[Swag.CallingConvention(.C)]
    alias FspDebugLogSetHandleFn          = func(NativeHandle)
    #[Swag.CallingConvention(.C)]
    alias FspFsctlStartServiceFn          = func()->s32

    // The loaded WinFsp runtime: its entry points, where it was staged, and who owns its
    // registration.
    struct WinFspApi
    {
        module: NativeModule

        // The runtime entry points, resolved once when the library is loaded.
        late
        {
            fsCreate:                 FspFileSystemCreateFn
            destroy:                  FspFileSystemDeleteFn
            setMountPoint:            FspFileSystemSetMountPointFn
            removeMountPoint:         FspFileSystemRemoveMountPointFn
            startDispatcher:          FspFileSystemStartDispatcherFn
            stopDispatcher:           FspFileSystemStopDispatcherFn
            addDirInfo:               FspFileSystemAddDirInfoFn
            setGuard:                 FspFileSystemSetGuardFn
            setSecurityDescriptor:    FspSetSecurityDescriptorFn
            deleteSecurityDescriptor: FspDeleteSecurityDescriptorFn
            registerServer:           WinFspRegistrationFn
            unregisterServer:         WinFspRegistrationFn
            setDebugLogHandle:        FspDebugLogSetHandleFn
            startService:             FspFsctlStartServiceFn
        }

        // The address of `FspSetSecurityDescriptor`, which `deleteSecurityDescriptor` is given
        // back to free what that function allocated.
        setSecurityAddress: maybe *const void

        runtimeRoot:     String
        dllPath:         String
        guardianDllPath: String

        // Mounts currently holding the runtime. The library, the portable driver registration
        // and the staged runtime tree are shared by every mount, so they are released when the
        // last one goes and not before. Mounts start and stop on the single worker the shell
        // schedules its operations on, so this needs no atomic.
        mountCount: u32

        portable:        bool
        registered:      bool
        guardianManaged: bool
        guardianProcess: bool
    }

    var g_WinFsp: WinFspApi

    func isElevated()->bool => IsUserAnAdmin() != 0

    // Loads the library at `path`; null when Windows cannot.
    func loadLibrary(path: string)->NativeModule
    {
        let path16 = Utf16.toZeroTerminated(path)
        return LoadLibraryW(path16.buffer)
    }
}
