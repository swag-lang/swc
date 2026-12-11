#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core

struct FontSample
{
    metrics: Array!{f32}
    pixels:  Array!{u8}
}

func renderFontSample(face: *TypeFace, size: u32, mode: FontRenderMode)->FontSample
{
    var result: #returntype
    var cache:  FontCache
    let font = cache.createFont(face, size, mode, true)
    result.metrics.add(font.height)
    for code in 33_u32 until 65
    {
        let glyph = font.getGlyphDesc(cast(rune, code))
        result.metrics.add([glyph.advanceX, glyph.advanceY, glyph.width, glyph.height, glyph.shiftX, glyph.shiftY])
    }

    for ref atlas in font.cache.atlases
    {
        result.pixels.add(atlas.data.toSlice())
    }

    return result
}

func sameFontSample(a, b: *const FontSample)->bool
{
    if a.metrics.count != b.metrics.count or a.pixels.count != b.pixels.count
    {
        return false
    }

    for value, index in a.metrics where value != b.metrics[index]
    {
        return false
    }

    for value, index in a.pixels where value != b.pixels[index]
    {
        return false
    }

    return true
}

// Separate renderers share a face, but their glyph pixels and metrics must match serial rendering.
#test
{
    // Test JIT executors run tasks inline, so workers cannot reach the two-party barrier.
    if Swag.jit()
    {
        return
    }

    let face = expect TypeFace.load(getTestFixturePath("segoe-ui.ttf"))
    for mode in [FontRenderMode.Bitmap, .Msdf]
    {
        let small = renderFontSample(face, 13, mode)
        let large = renderFontSample(face, 27, mode)
        var start, ready: u32
        var tasks:        [2] Swag.Task!{bool}
        var workers:      [2] Swag.Executor
        for ref task, index in tasks
        {
            workers[index].start()
            task.submit(func|face, mode, index, small = ref small, large = ref large, start = ref start, ready = ref ready|()->bool
            {
                discard Swag.atomicAdd(ready, 1)
                while Swag.atomicLoad(start) == 0
                {
                    Threading.Thread.yield()
                }

                for 3
                {
                    let sample = renderFontSample(face, index == 0 ? 13 : 27, mode)
                    if not sameFontSample(ref sample, index == 0 ? small : large)
                    {
                        return false
                    }
                }

                return true
            },
                        executor: ref workers[index])
        }

        while Swag.atomicLoad(ref ready) != 2
        {
            Threading.Thread.yield()
        }

        discard Swag.atomicExchange(ref start, 1)
        for ref task in tasks
        {
            Swag.require(expect task.take())
        }
    }
}
