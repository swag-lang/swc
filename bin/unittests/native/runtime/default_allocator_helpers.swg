internal struct TestAllocationHeader
{
    totalSize: u64
    _padding:  u64
}

internal const TestAllocationHeaderSize = #sizeof(TestAllocationHeader)

internal func test-alloc(size: u64)->maybe [*] void
{
    if size > Swag.U64.Max - TestAllocationHeaderSize
    {
        return null
    }

    var request: Swag.AllocatorRequest
    request.size      = size + TestAllocationHeaderSize
    request.alignment = 16
    let allocator = unwrap Swag.getContext().allocator
    allocator.alloc(ref request)
    if not request.address
    {
        return null
    }

    let header = cast(*TestAllocationHeader, request.address)
    header.totalSize = request.size
    header._padding  = 0
    return cast([*] void, (cast([*] u8, header) + TestAllocationHeaderSize))
}

internal func testRealloc(ptr: maybe [*] void, size: u64)->maybe [*] void
{
    if not ptr
    {
        return test-alloc(size)
    }
    if not size
    {
        testFree(ptr)
        return null
    }
    if size > Swag.U64.Max - TestAllocationHeaderSize
    {
        return null
    }

    let header = cast(*TestAllocationHeader, (cast([*] u8, ptr) - TestAllocationHeaderSize))
    var request: Swag.AllocatorRequest
    request.address   = header
    request.oldSize   = header.totalSize
    request.size      = size + TestAllocationHeaderSize
    request.alignment = 16
    let allocator = unwrap Swag.getContext().allocator
    allocator.realloc(ref request)
    if not request.address
    {
        return null
    }

    let replacement = cast(*TestAllocationHeader, request.address)
    replacement.totalSize = request.size
    replacement._padding  = 0
    return cast([*] void, (cast([*] u8, replacement) + TestAllocationHeaderSize))
}

internal func testFree(ptr: maybe [*] void)
{
    if not ptr
    {
        return
    }

    let header = cast(*TestAllocationHeader, (cast([*] u8, ptr) - TestAllocationHeaderSize))
    var request: Swag.AllocatorRequest
    request.address = header
    request.size    = header.totalSize
    let allocator = unwrap Swag.getContext().allocator
    allocator.free(ref request)
}
