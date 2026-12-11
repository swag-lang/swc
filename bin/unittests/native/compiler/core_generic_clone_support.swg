#global internal
using Swag

namespace GenericCloneCodegenSupport
{
    func helperFree(buffer: maybe [*] void, size: u64, allocator: maybe IAllocator = null)
    {
        if not buffer
        {
            return
        }

        var req: AllocatorRequest
        req.size    = size
        req.address = buffer

        let talloc = unwrap (allocator orelse Swag.getContext().allocator)
        talloc.free(ref req)
    }

    func helperRealloc(buffer: maybe [*] void, newSize: u64, oldSize: u64, allocator: maybe IAllocator = null)->maybe [*] void
    {
        var req: AllocatorRequest
        req.address = buffer
        req.size    = newSize
        req.oldSize = oldSize

        let talloc = unwrap (allocator orelse Swag.getContext().allocator)
        talloc.realloc(ref req)
        return req.address
    }

    struct BufferBox!{T}
    {
        allocator: maybe IAllocator
        buffer:    maybe [*] T
        count:     u64
        capacity:  u64
    }

    impl BufferBox
    {
        mtd reserve(newCapacity: u64)
        {
            if newCapacity <= .capacity
            {
                return
            }

            .buffer   = cast(maybe [*] T, helperRealloc(.buffer, newCapacity * #sizeof(T), .capacity * #sizeof(T), .allocator))
            .capacity = newCapacity
        }

        mtd toSlice()->[..] T
        {
            return Swag.makeSlice(.buffer, .count)
        }

        mtd add(value: T)
        {
            let buf = unwrap .buffer
            buf[.count] = value
            .count      += 1
        }

        mtd free()
        {
            helperFree(.buffer, .capacity * #sizeof(T), .allocator)
            .buffer = null
            .count, .capacity = 0
        }
    }

    struct PtrBox!{T}
    {
        values: BufferBox!{*T}
    }

    impl PtrBox
    {
        mtd addNew(value: T)
        {
            let ptr = cast(*T, unwrap test-alloc(#sizeof(T)))
            deref ptr = value
            .values.add(ptr)
        }

        mtd clear()
        {
            for item in .values.toSlice()
            {
                testFree(item)
            }
            .values.count = 0
        }
    }

    struct OwnedPtrVisitBox!{T}
    {
        first:  maybe *T
        second: maybe *T
        count:  u64
    }

    impl OwnedPtrVisitBox
    {
        #[Swag.Macro]
        mtd const opVisit!{ptr: bool}(stmt: #code(item, index: u64))
            where not ptr
        {

            if me.count > 0
            {
                #inject(stmt, item = me.first, index = 0_u64)
            }

            if me.count > 1
            {
                #inject(stmt, item = me.second, index = 1_u64)
            }
        }

        mtd addNew(value: T)
        {
            let ptr = cast(*T, unwrap test-alloc(#sizeof(T)))
            deref ptr = value
            if .count == 0
            {
                .first = ptr
            }
            else
            {
                .second = ptr
            }
            .count += 1
        }

        mtd clearOwned()
        {
            for item in me
            {
                testFree(item)
            }
            .first  = null
            .second = null
            .count  = 0
        }
    }
}

#test
{
    var box: GenericCloneCodegenSupport.BufferBox!{u32}
    box.reserve(4)
    box.add(11)
    box.add(22)

    let values = box.toSlice()
    Swag.require(values[0] == 11)
    Swag.require(values[1] == 22)

    box.free()
}

#test
{
    var box: GenericCloneCodegenSupport.PtrBox!{s32}
    box.values.reserve(2)
    box.addNew(7)
    box.addNew(9)

    let values = box.values.toSlice()
    Swag.require(deref values[0] == 7)
    Swag.require(deref values[1] == 9)

    box.clear()
    box.values.free()
}

#test
{
    var values: GenericCloneCodegenSupport.OwnedPtrVisitBox!{s32}
    values.addNew(3)
    values.addNew(5)

    Swag.require(deref unwrap values.first == 3)
    Swag.require(deref unwrap values.second == 5)

    values.clearOwned()
    Swag.require(values.count == 0)
}
