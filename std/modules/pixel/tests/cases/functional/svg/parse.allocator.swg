using Core

// A copied drawing owns the contours that were materialized in its source.
#test
{
    const Source = "<svg width='24' height='24'><g pathLength='50'><ellipse cx='12' cy='12' rx='4' ry='7' fill='red'/></g></svg>"
    var allocator: Swag.Allocator
    allocator.setup()
    allocator.configure(false, false, false, false, false)
    let backing: Swag.IAllocator = ref allocator
    Memory.withAllocator(backing)
    {
        var copied: Svg.Drawing
        scope
        {
            let drawing = expect Svg.Drawing.parse(Source)
            copied = drawing
        }

        Swag.require(copied.shapeCount() == 1)
    }

    Swag.require(allocator.stats().countAlloc == 0)
}
