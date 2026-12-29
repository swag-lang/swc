#global export
#global namespace Vulkan

using Core

#static if #os == Swag.TargetOs.Windows
{
    // File name of the Vulkan loader installed with the driver.
    const LoaderLibraryName = "vulkan-1.dll"
}
else
{
    // File name of the Vulkan loader installed with the driver.
    const LoaderLibraryName = "libvulkan.so.1"
}

// Reports a Vulkan command that returned an error code.
struct ResultError
{
    public
    {
        using base:  Swag.BaseError     // Error state.
        result:      VkResult           // The negative result code the command returned.
        memoryHeaps: u32                // Bits of the heaps that refused this allocation, indexed as [[Gpu.DeviceMemory.heaps]]. Zero denotes an unavailable heap mask.
    }
}

// Reports a command that a dispatch table requires but the implementation does not expose.
struct EntryPointError
{
    public
    {
        using base: Swag.BaseError     // Error state.
        name:       string             // Name of the missing command, such as `vkCmdBeginRendering`.
    }
}

// Returns `address`, or fails with an [[Gpu.Vulkan.EntryPointError]] naming `name` when it is null.
func requireEntryPoint(address: maybe *const void, name: string)->*const void fail
    where result from address
{
    if not address
    {
        fail EntryPointError{"a Vulkan command required by the dispatch table is missing", name: name}
    }

    return address
}

// Fails with a [[Gpu.Vulkan.ResultError]] when `result` is an error code. Its message names
// `operation` and the code, such as `vkQueueSubmit2 returned VkResult.VK_ERROR_DEVICE_LOST`.
//
// Success codes, including `VK_INCOMPLETE`, `VK_NOT_READY`, `VK_TIMEOUT` and
// `VK_SUBOPTIMAL_KHR`, pass. Inspect the result directly where they matter.
func check(result: VkResult, operation: string = "Vulkan command") fail
{
    if cast(s32, result) < 0
    {
        fail ResultError{Errors.mkString(Format.toString("% returned %", operation, result)), result: result}
    }
}

// Runs the two-call enumeration idiom of Vulkan and returns every element.
//
// `query` receives the count and, on the second call, storage for that many elements. It is
// called again while it answers `VK_INCOMPLETE`, which happens when the set grows between calls.
func enumerate!{T}(query: func||(*u32, maybe [*] T)->VkResult)->Array!{T} fail
{
    var result: #returntype
    for
    {
        var count: u32
        try check(query(ref count, null))
        result.resize(count)
        let status = query(ref count, result.buffer)
        try check(status)
        result.resize(count)
        if status != .VK_INCOMPLETE
        {
            break
        }
    }

    return result
}

// The loader [[Gpu.Vulkan.Loader.process]] returns, and whether it is loaded.
private var g_ProcessLoader:      Loader
private var g_ProcessLoaderReady: bool
private var g_ProcessLoaderMutex: Swag.Mutex

// The first instance the process closed. It is never destroyed.
private var g_KeptInstance:      VkInstance
private var g_KeptInstanceMutex: Swag.Mutex

// Ends the use of `instance`, whose devices and messenger are already destroyed.
//
// The Vulkan loader unloads the drivers with the last instance of the process, and the Intel driver
// for Windows then corrupts the heap or hangs while it frees the data of its threads. The first
// instance closed is therefore kept until the process ends, which holds every driver loaded.
internal func closeInstance(vki: *const InstanceTable, instance: VkInstance)
{
    g_KeptInstanceMutex.lock()
    defer g_KeptInstanceMutex.unlock()
    if g_KeptInstance == cast(VkInstance, 0)
    {
        g_KeptInstance = instance
        return
    }

    vki.vkDestroyInstance(instance, null)
}

// Owns the system Vulkan loader and its entry points that need no instance.
//
// The loader library stays open while this value lives. Instance and device tables resolved
// through it borrow the library: drop them, and destroy their instances and devices, first.
#[Swag.NoCopy]
struct Loader
{
    library: NativeLibrary

    public readonly
    {
        late resolveInstance: InstanceResolver     // vkGetInstanceProcAddr of the loader.
        globalTable: GlobalTable     // Entry points that need no instance.
    }
}

impl Loader
{
    // Wraps an entry-point resolver which remains valid for the lifetime of the loader.
    func fromResolver(resolver: InstanceResolver)->Loader fail
    {
        var result: #returntype
        result.resolveInstance = resolver
        result.globalTable     = try GlobalTable.load(resolver)
        return result
    }

    // Loads the system Vulkan loader, `libvulkan.so.1` on Linux and `vulkan-1.dll` on Windows.
    //
    // Fails when the library is missing or does not export `vkGetInstanceProcAddr`.
    func load()->Loader fail => try loadFrom(LoaderLibraryName)

    // Returns the system Vulkan loader of the process, loaded by the first call and kept until
    // the process ends.
    //
    // Every device of the process resolves its tables through this one loader. Fails as
    // [[Gpu.Vulkan.Loader.load]] does, and the next call tries again. Safe to call from several
    // threads.
    func process()->*const Loader fail
    {
        g_ProcessLoaderMutex.lock()
        defer g_ProcessLoaderMutex.unlock()
        if not g_ProcessLoaderReady
        {
            g_ProcessLoader      = try load()
            g_ProcessLoaderReady = true
        }

        return ref g_ProcessLoader
    }

    // Loads a Vulkan loader from `path`, such as a loader shipped beside the application.
    func loadFrom(path: string)->Loader fail
    {
        var result: #returntype
        result.library = try NativeLibrary.load(path)
        let address = result.library.symbol("vkGetInstanceProcAddr")
        if not address
        {
            fail Swag.SystemError{"the Vulkan loader does not export vkGetInstanceProcAddr"}
        }

        result.resolveInstance = cast(InstanceResolver, address)
        result.globalTable     = try GlobalTable.load(result.resolveInstance)
        return result
    }

    // Returns the highest instance version the loader supports, as a packed version number.
    //
    // A Vulkan 1.0 loader, which has no `vkEnumerateInstanceVersion`, answers `VK_API_VERSION_1_0`.
    mtd const instanceVersion()->u32
    {
        let enumerateVersion = .globalTable.vkEnumerateInstanceVersion
        if not enumerateVersion
        {
            return VK_API_VERSION_1_0
        }

        var version = VK_API_VERSION_1_0
        if enumerateVersion(ref version) != .VK_SUCCESS
        {
            return VK_API_VERSION_1_0
        }

        return version
    }

    // Resolves the instance and physical-device entry points of `instance`.
    //
    // Fails with an [[Gpu.Vulkan.EntryPointError]] when a command of Vulkan 1.0 to 1.3 is missing.
    mtd const loadInstance(instance: VkInstance)->InstanceTable fail => try InstanceTable.load(.resolveInstance, instance)

    // Resolves the entry points of `device` directly from its driver.
    //
    // Calls through the returned table skip the loader trampoline. Fails when `instance` does
    // not expose `vkGetDeviceProcAddr`, or with an [[Gpu.Vulkan.EntryPointError]] when a command of
    // Vulkan 1.0 to 1.3 is missing: the device must support Vulkan 1.3.
    mtd const loadDevice(instance: VkInstance, device: VkDevice)->DeviceTable fail
    {
        let address = .resolveInstance(instance, "vkGetDeviceProcAddr".buffer)
        if not address
        {
            fail Swag.SystemError{"the Vulkan instance does not expose vkGetDeviceProcAddr"}
        }

        return try DeviceTable.load(cast(DeviceResolver, address), device)
    }
}

// Returns the text of a fixed-size, zero-terminated name such as `deviceName` or `extensionName`.
//
// The result borrows `name`. Without a zero byte, the whole array is the text.
func toString(name: [..] const u8)->string
{
    for byte, index in name where byte == 0
    {
        return cast(string, name[0 until index])
    }

    return cast(string, name)
}
