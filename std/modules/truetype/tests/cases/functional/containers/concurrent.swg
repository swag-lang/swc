using Swag, Core

// Separate workers can retain a common source and render independently.
#test
{
    // JIT executors run submitted work inline, so a two-worker barrier cannot complete there.
    if Swag.jit()
    {
        return
    }

    let bytes  = buildFontCollection(["arial-regular.ttf", "arial-bold.ttf"])
    let source = FontSource.copy(bytes.toSlice())
    var ready:   u32
    var tasks:   [2] Swag.Task!{bool}
    var workers: [2] Swag.Executor
    for ref task, index in tasks
    {
        workers[index].start()
        task.submit(func|source = ref source, ready = ref ready, index|()->bool
        {
            discard Atomic.add(ready, 1)
            while Atomic.get(ready) != 2
            {
                Threading.Thread.yield()
            }

            for _ in 4
            {
                let face = expect source.loadFace(cast(u32, index))
                defer face.destroy()
                expect face.setPixelSize(0, 20)
                expect face.loadChar('A', .Render)
                if face.isBold() != (index == 1) or not face.glyph.bitmap.rows
                {
                    return false
                }
            }

            return true
        },
                    executor: ref workers[index])
    }

    for ref task in tasks
    {
        Swag.require(expect task.take())
    }
}

// The two threads can publish the same lazy CFF name index.
private struct CffNameLookup
{
    late font:  *CffFont
    late start: *Swag.Semaphore
    glyph:      u32
}

private func lookupCffName(thread: *const Threading.Thread)
{
    let lookup = cast(*CffNameLookup, unwrap thread.userParam)
    lookup.start.acquire()
    lookup.glyph = lookup.font.glyphIndexByName("exclamsmall")
}

#test
{
    let bytes = buildCffExpertEncoding()
    for _ in 16
    {
        var font   = expect parseCffFont(FontTable.copy(bytes.toSlice()))
        var start:   Swag.Semaphore
        var first  = CffNameLookup{font: ref font, start: ref start}
        var second = CffNameLookup{font: ref font, start: ref start}
        var threads: [2] Threading.Thread
        discard expect threads[0].init(ref lookupCffName, ref first)
        discard expect threads[1].init(ref lookupCffName, ref second)
        discard expect threads[0].start()
        discard expect threads[1].start()
        start.release(2)
        threads[0].wait()
        threads[1].wait()
        Swag.require(first.glyph == 2 and second.glyph == 2 and font.nameIndex.tryGet() != null)
    }
}

// Worker faces share the CFF program and keep it alive after the source handle is released.
#test
{
    // JIT executors run submitted work inline, so a two-worker barrier cannot complete there.
    if Swag.jit()
    {
        return
    }

    let bytes = buildCffExpertEncoding()
    var allocator: Swag.Allocator
    allocator.setup()
    defer allocator.releaseAll()
    let allocatorView: IAllocator = ref allocator
    let baseline = allocator.stats().countAlloc

    var source = FontSource.copy(bytes.toSlice(), allocatorView)
    var ready:   u32
    var tasks:   [2] Swag.Task!{maybe *Face}
    var workers: [2] Swag.Executor
    for ref task, index in tasks
    {
        workers[index].start()
        task.submit(func|source = ref source, ready = ref ready|()->maybe *Face
        {
            discard Atomic.add(ready, 1)
            while Atomic.get(ready) != 2
            {
                Threading.Thread.yield()
            }

            return expect source.loadFace()
        },
                    executor: ref workers[index])
    }

    let first  = unwrap (expect tasks[0].take())
    let second = unwrap (expect tasks[1].take())
    source = {}

    let firstImpl  = first
    let secondImpl = second
    Swag.require(firstImpl.cffFont() == secondImpl.cffFont())
    Swag.require(firstImpl.cffFont().charStrings.count() == first.glyphCount)
    Swag.require(first.size.metrics.xPpem == second.size.metrics.xPpem)
    expect first.setPixelSize(0, 20)
    Swag.require(first.size.metrics.xPpem != second.size.metrics.xPpem)
    first.destroy()
    second.destroy()
    Swag.require(allocator.stats().countAlloc == baseline)
}
