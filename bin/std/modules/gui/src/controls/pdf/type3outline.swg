#global internal
#global namespace Pdf

using Core, Pixel

private struct Type3OutlineStorage
{
    allocator:  maybe Swag.IAllocator
    references: s32 = 1
    path:       LinePathList
    bounds:     Math.Rectangle
}

// Owns immutable glyph geometry shared by the reader and placed path items.
struct Type3Outline
{
    private storage: maybe *Type3OutlineStorage
}

impl Type3Outline
{
    func create(path: #move LinePathList)->Type3Outline
    {
        let allocator = Swag.getContext().allocator
        let storage   = Memory.new!{Type3OutlineStorage}(allocator)
        storage.allocator = allocator
        storage.bounds    = path.controlBounds()
        storage.path      = #move path
        return {storage: storage}
    }

    mtd opPostCopy()
    {
        if let storage = .storage
        {
            Atomic.add(ref storage.references, 1)
        }
    }

    mtd opDrop()
    {
        let storage = .storage
        .storage = null
        if let storage = storage where Atomic.add(ref storage.references, -1) == 1
        {
            Memory.delete(storage, #copy storage.allocator)
        }
    }

    mtd const path()->maybe *const LinePathList => .storage ? ref .storage.path : null

    mtd const controlBounds()->Math.Rectangle => .storage ? .storage.bounds : {}
}
