#global #[Swag.StrictSafety]
#global private

using Swag

struct PageCommitShared
{
    allocator: IAllocator
    ready:     u32
    start:     u32
    done:      u32
    errors:    u32
}

struct RemoteFreeShared
{
    allocator:  IAllocator
    addresses:  [256] u64
    ready:      u32
    start:      u32
    nextWorker: u32
    done:       u32
    errors:     u32
}

func remoteFreeWorker(thread: *const Threading.Thread)
{
    var shared: *RemoteFreeShared
    #[Swag.Trusted("The thread was started with the address of this type, which the test keeps until it waits for the thread")]
    {
        shared = cast(*RemoteFreeShared, unwrap thread.userParam)
    }
    discard Swag.atomicAdd(ref shared.ready, 1)
    while Swag.atomicLoad(ref shared.start) == 0
    {
        Threading.Thread.yield()
    }

    let first = Swag.atomicAdd(ref shared.nextWorker, 1) * (shared.addresses.count / 4)
    for offset in shared.addresses.count / 4
    {
        let i       = first + offset
        let address = shared.addresses[i]
        #[Swag.Trusted("The test allocated 64 bytes at this address, and only this worker reads and frees them")]
        {
            let bytes = cast([*] u8, address)
            if bytes[0] != cast(u8, i) or bytes[63] != cast(u8, i ^ 0xA5)
            {
                discard Swag.atomicAdd(ref shared.errors, 1)
            }

            var request: AllocatorRequest
            request.address = cast(*void, address)
            request.size    = 64
            shared.allocator.free(ref request)
        }

        if (offset & 7) == 7
        {
            Threading.Thread.yield()
        }
    }

    discard Swag.atomicAdd(ref shared.done, 1)
}

func pageCommitWorker(thread: *const Threading.Thread)
{
    var shared: *PageCommitShared
    #[Swag.Trusted("The thread was started with the address of this type, which the test keeps until it waits for the thread")]
    {
        shared = cast(*PageCommitShared, unwrap thread.userParam)
    }
    discard Swag.atomicAdd(ref shared.ready, 1)
    while Swag.atomicLoad(ref shared.start) == 0
    {
        Threading.Thread.yield()
    }

    for round in 512
    {
        let sizes = [128_u64, 4096, 32768, 65536]
        let size  = sizes[round % sizes.count]
        var addresses: [48] u64
        for i in addresses.count
        {
            var request: AllocatorRequest
            request.size = size
            #[Swag.Trusted("The allocator gives a block of the requested size, which is the one that the offsets stay below")]
            {
                shared.allocator.alloc(ref request)
                Swag.require(request.address != null)
                let bytes = cast([*] u8, request.address)
                bytes[0]        = cast(u8, i)
                bytes[size - 1] = cast(u8, (round & 255))
                addresses[i]    = cast(u64, request.address)
            }

        }

        Threading.Thread.yield()
        for i in addresses.count
        {
            #[Swag.Trusted("This worker allocated 'size' bytes at this address, and only it reads and frees them")]
            {
                let bytes = cast([*] u8, addresses[i])
                if bytes[0] != cast(u8, i) or bytes[size - 1] != cast(u8, (round & 255))
                {
                    discard Swag.atomicAdd(ref shared.errors, 1)
                }

                var request: AllocatorRequest
                request.address = cast(*void, addresses[i])
                shared.allocator.free(ref request)
            }

        }

        Swag.releaseAllocatorThreadCache()
    }

    discard Swag.atomicAdd(ref shared.done, 1)
}

// Concurrent trim and statistics must not see a partially initialized page or release a segment being committed.
#test
{
    var allocator: Allocator
    allocator.setup()
    defer allocator.releaseAll()
    var backing: Swag.IAllocator
    #[Swag.Trusted("The allocator is a local of the test, which waits for its workers before it releases it")]
    {
        backing = ref allocator
    }

    var shared = PageCommitShared{allocator: backing}

    var threads: [4] Threading.Thread
    for ref thread in threads
    {
        discard expect thread.init(ref pageCommitWorker, ref shared)
        discard expect thread.start()
    }

    while Swag.atomicLoad(ref shared.ready) != threads.count
    {
        Threading.Thread.yield()
    }

    discard Swag.atomicExchange(ref shared.start, 1)

    while Swag.atomicLoad(ref shared.done) != threads.count
    {
        allocator.trim()
        let snapshot = allocator.stats()
        Swag.require(snapshot.countAlloc + snapshot.countFree <= snapshot.countPage * 4096)
        Swag.require(snapshot.sizeAlloc + snapshot.sizeCached <= snapshot.countPage * 512 * 1024)
        Threading.Thread.yield()
    }

    for ref thread in threads
    {
        thread.wait()
    }

    allocator.trim()
    let stats = allocator.stats()
    Swag.require(shared.errors == 0)
    Swag.require(stats.countAlloc == 0)
    Swag.require(stats.countPage == 0)
    Swag.require(stats.countSegment == 0)
}

// A page owned by this thread must accept concurrent frees from other threads and retire after
// collection.
#test
{
    var allocator: Allocator
    allocator.setup()
    defer allocator.releaseAll()

    var backing: Swag.IAllocator
    #[Swag.Trusted("The allocator is a local of the test, which waits for its workers before it releases it")]
    {
        backing = ref allocator
    }

    var shared = RemoteFreeShared{allocator: backing}

    for i in shared.addresses.count
    {
        var request: AllocatorRequest
        request.size = 64
        #[Swag.Trusted("The allocator gives a block of 64 bytes, which is the requested size")]
        {
            shared.allocator.alloc(ref request)
            Swag.require(request.address != null)
            let bytes = cast([*] u8, request.address)
            bytes[0]  = cast(u8, i)
            bytes[63] = cast(u8, i ^ 0xA5)
            shared.addresses[i] = cast(u64, request.address)
        }
    }

    var threads: [4] Threading.Thread
    for i in threads.count
    {
        discard expect threads[i].init(ref remoteFreeWorker, ref shared)
        discard expect threads[i].start()
    }

    while Swag.atomicLoad(ref shared.ready) != threads.count
    {
        Threading.Thread.yield()
    }

    discard Swag.atomicExchange(ref shared.start, 1)

    while Swag.atomicLoad(ref shared.done) != threads.count
    {
        allocator.trim()
        let snapshot = allocator.stats()
        Swag.require(snapshot.countAlloc <= shared.addresses.count)
        Threading.Thread.yield()
    }

    for ref thread in threads
    {
        thread.wait()
    }

    Swag.releaseAllocatorThreadCache()
    allocator.trim()
    let stats = allocator.stats()
    Swag.require(shared.errors == 0)
    Swag.require(stats.countAlloc == 0)
    Swag.require(stats.countPage == 0)
    Swag.require(stats.countSegment == 0)
}
