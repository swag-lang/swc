#global internal

using Core, Core.Math

// Serves the files of a test from memory.
struct MemorySource
{
    names: Array!{String}
    files: Array!{Array!{u8}}
}

impl MemorySource
{
    mtd addText(name, text: string)
    {
        var bytes: Array!{u8}
        bytes.add(Latin1.trim(text))
        .names.add(name)
        .files.add(bytes)
    }

    mtd addImage(name: string, width, height: s32, format: Pixel.PixelFormat, pixels: [..] const u8)
    {
        let image = Pixel.Image.create(width, height, format, pixels)
        let bytes = expect image.encodeToBytes("image.png")
        .names.add(name)
        .files.add(bytes)
    }
}

impl Usd.IAssetSource for MemorySource
{
    mtd impl read(path: string)->Array!{u8} fail
    {
        for name, index in .names where deref name == path
        {
            return .files[index]
        }

        fail Usd.invalidError("USD file \"%\" is missing", path)
    }
}

// Returns a builder over `stage`, whose prims have no node yet.
func createBuilder(stage: *const Usd.Layer, source: *MemorySource, options: ImportOptions = {})->Usd.SceneBuilder
{
    var result = Usd.SceneBuilder{stage: stage, source: source, options: options}
    result.primNodes.resize(stage.prims.count)
    for ref node in result.primNodes
    {
        deref node = Usd.NoNode
    }

    return result
}

func parseStage(text: string)->Usd.Layer => expect Usd.readText(Latin1.trim(text), "test.usda")

// Calls `visit` with copies of `text` that each have one byte changed or an end cut off, the same
// ones at every run.
func forEachDamaged(text: string, count: u64, visit: func(string))
{
    var state = 0x9E3779B9_u32
    for round in count
    {
        state = cast #wrap(u32, cast(u64, state) * 1664525 + 1013904223)
        let place = cast(u64, state >> 8) % text.count
        if round % 8 == 0
        {
            visit(text[0 until place])
            continue
        }

        // Digits, brackets and separators hurt a parsed stage more than letters.
        const Bytes = "0123456789-()[],.\"/<>= a"
        var copy = String.from(text)
        copy[place] = Bytes[state % Bytes.count]
        visit(copy)
    }
}
