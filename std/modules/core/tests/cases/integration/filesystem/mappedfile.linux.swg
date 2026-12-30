#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Linux
#global private

// Procfs reports zero size even when a file contains a readable prefix.
#[Swag.TestTag("integration.filesystem")]
#test
{
    const Source = "/proc/self/cmdline"
    const Prefix = 16_u64
    let info = expect File.info(Source)
    Swag.require(info.size == 0)
    let original = expect File.readAllBytes(Source)
    Swag.require(original.count > Prefix)

    for limit in [0_u64, Prefix, original.count + 1]
    {
        let count   = Math.min(limit, original.count)
        var calls:    u32
        var lastSize: u64
        let observe = func|ref calls, ref lastSize|(completed, total: u64)->bool
        {
            if calls == 0
            {
                Swag.require(completed == 0 and total == 0)
            }

            calls    += 1
            lastSize = total
            return true
        }

        var snapshot = expect File.MappedFile.openSnapshot(Source, limit, progress: observe)
        Swag.require(calls > 0 and lastSize == count)
        Swag.require(expect snapshot.size() == count)
        var region = expect snapshot.mapAll()
        Swag.require(region.isOpen())
        Swag.require(Slice.equals(region.bytes(), original.toSlice()[until count]))
    }
}

// Page release must not discard anonymous bytes, including neighboring data on boundary pages.
#[Swag.TestTag("integration.memory")]
#test
{
    var size: u64
    #[Swag.Trusted("The call takes only numbers")]
    {
        size = cast(u64, Linux.getpagesize()) * 3
    }

    var memory: maybe *void
    #[Swag.Trusted("A new mapping at an address that the kernel chooses")]
    {
        memory = Linux.mmap(null, size, Linux.PROT_READ | Linux.PROT_WRITE, Linux.MAP_PRIVATE | Linux.MAP_ANONYMOUS, -1, 0)
    }

    Swag.require(cast(s64, memory) != -1 and memory != null)
    defer
    {
        #[Swag.Trusted("This is the mapping and the size that mmap gave above")]
        {
            discard Linux.munmap(memory, size)
        }
    }

    var bytes: [..] u8
    #[Swag.Trusted("mmap gave a mapping of size bytes, which stays until the munmap below")]
    {
        bytes = Swag.makeSlice(cast([*] u8, memory), size)
    }

    for ref value, index in bytes
    {
        deref value = cast(u8, (index % 239))
    }

    File.MappedRegion.releasePages(bytes[until 0])
    File.MappedRegion.releasePages(bytes[17 until size - 23])
    File.MappedRegion.releasePages(bytes)
    for value, index in bytes
    {
        Swag.require(value == cast(u8, (index % 239)))
    }

    var stack: [512] u8
    stack[0]   = 19
    stack[511] = 73
    File.MappedRegion.releasePages(stack)
    Swag.require(stack[0] == 19 and stack[511] == 73)
}

// A private dirty mapping keeps its changes while the backing file remains unchanged.
#[Swag.TestTag("integration.memory")]
#test
{
    var descriptor: s32
    #[Swag.Trusted("A literal ends with a zero byte and lasts as long as the program")]
    {
        descriptor = Linux.memfd_create("swag-core-release-pages".buffer, Linux.MFD_CLOEXEC)
    }

    Swag.require(descriptor >= 0)
    defer
    {
        #[Swag.Trusted("The call takes only numbers")]
        {
            discard Linux.close(descriptor)
        }
    }

    var size: u64
    #[Swag.Trusted("The call takes only numbers")]
    {
        size = cast(u64, Linux.getpagesize()) * 2
    }

    var resized: s32
    #[Swag.Trusted("The call takes only numbers")]
    {
        resized = Linux.ftruncate(descriptor, cast(s64, size))
    }

    Swag.require(resized == 0)

    var shared: maybe *void
    #[Swag.Trusted("A new mapping at an address that the kernel chooses")]
    {
        shared = Linux.mmap(null, size, Linux.PROT_READ | Linux.PROT_WRITE, Linux.MAP_SHARED, descriptor, 0)
    }

    Swag.require(cast(s64, shared) != -1 and shared != null)
    defer
    {
        #[Swag.Trusted("This is the mapping and the size that mmap gave above")]
        {
            discard Linux.munmap(shared, size)
        }
    }

    var original: [..] u8
    #[Swag.Trusted("mmap gave a mapping of size bytes, which stays until the munmap below")]
    {
        original = Swag.makeSlice(cast([*] u8, shared), size)
    }

    original[0]        = 31
    original[size - 1] = 47

    var view: maybe *void
    #[Swag.Trusted("A new mapping at an address that the kernel chooses")]
    {
        view = Linux.mmap(null, size, Linux.PROT_READ | Linux.PROT_WRITE, Linux.MAP_PRIVATE, descriptor, 0)
    }

    Swag.require(cast(s64, view) != -1 and view != null)
    defer
    {
        #[Swag.Trusted("This is the mapping and the size that mmap gave above")]
        {
            discard Linux.munmap(view, size)
        }
    }

    var changed: [..] u8
    #[Swag.Trusted("mmap gave a mapping of size bytes, which stays until the munmap below")]
    {
        changed = Swag.makeSlice(cast([*] u8, view), size)
    }

    Swag.require(changed[0] == 31 and changed[size - 1] == 47)
    changed[0]        = 99
    changed[size - 1] = 100
    File.MappedRegion.releasePages(changed[1 until size - 1])
    Swag.require(changed[0] == 99 and changed[size - 1] == 100)
    Swag.require(original[0] == 31 and original[size - 1] == 47)
}
