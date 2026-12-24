#global private

#test
{
    var allocator: Swag.Allocator
    allocator.setup()
    Swag.require(allocator.detectLeaks == #hastag("Swag.AllocatorDiagnostics"))
    allocator.configure(false, false, false, false, false)

    let itf     = Swag.makeInterface(ref allocator, #typeof(allocator), Swag.IAllocator)
    var request = Swag.AllocatorRequest{size: 128}
    itf.alloc(ref request)
    Swag.require(request.address != null)
    itf.free(ref request)
    Swag.require(allocator.stats().countAlloc == 0)
}

#static if not #hastag("Swag.AllocatorDiagnostics")
{
    #test
    {
        for mode in 5
        {
            let caught = Swag.catchPanic(func|mode|() {
                var allocator: Swag.Allocator
                allocator.setup()
                allocator.configure(mode == 0, mode == 1, mode == 2, mode == 3, mode == 4)
            })
            Swag.require(caught.raised)
            Swag.require(caught.message() == "allocator diagnostics need compiler tag 'Swag.AllocatorDiagnostics'; add '--tag Swag.AllocatorDiagnostics' before compiling")
        }
    }
}
