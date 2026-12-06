#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Pixel

struct StateImageWnd
{
    using wnd: Wnd
    image:     Image
}

impl IWnd for StateImageWnd
{
    mtd impl onSerializeStateEvent(evt: *SerializeStateEvent)
    {
        catch evt.serializer.serialize("StateImageWnd.image", ref .image)
    }
}

// Ordinary application state uses an SCC envelope and TagBin.
#test
{
    let path = Testing.tempFilePath("gui-state-", ".scc")
    defer discard catch File.delete(path)

    var app: Application
    app.setStatePath(path)
    expect app.saveState()
    Swag.require(expect Scc.hasSignature(path))

    var reader: Scc.Reader
    expect reader.initialize(path)
    Swag.require(reader.kind() == expect Guid128.parse("89c98d18-11dc-42a0-910c-4bb64b3e2776"))
    Swag.require(reader.chunks().count == 1)
    Swag.require(reader.manifest().name == Path.fileName(path))
    let current = expect reader.readChunk(reader.chunks()[0].id)
    discard expect Serialization.TagBin.decode(current.toSlice())

}

#test
{
    let path = Testing.tempFilePath("gui-unreadable-state-", ".scc")
    defer discard catch File.delete(path)
    let original = "incomplete legacy state"
    expect File.writeAllBytes(path, original)

    var app: Application
    app.setStatePath(path)
    var loadError: Swag.Error
    catch app.loadState() into loadError
    Swag.require(loadError.value() != null)

    var saveError: Swag.Error
    catch app.saveState() into saveError
    Swag.require(saveError.value() is Errors.InvalidFormatError)
    let stored = expect File.readAllBytes(path)
    Swag.require(Slice.equals(stored.toSlice(), original))
}

// An image larger than one TagBin value can round-trip with its window state.
#test
{
    let path = Testing.tempFilePath("gui-pixel-state-", ".scc")
    defer discard catch File.delete(path)
    var host: Testing.HeadlessHost
    host.setup(320, 240)
    let window = Wnd.create!{StateImageWnd}(ref host.surfaceWnd, {0, 0, 1, 1})
    host.surface.setView(window)
    window.image = Image.create(4200, 4200, .RGBA8)
    window.image.fill(Color.fromRgb(17, 81, 163))
    let expected = Hash.Crc32.compute(window.image.pixels.toSlice())

    host.app.setStatePath(path)
    expect host.app.saveState()

    var reader: Scc.Reader
    expect reader.initialize(path)
    var pixelBlocks: u32
    for ref chunk in reader.chunks() where chunk.typeId == SccImage.pixelType()
    {
        pixelBlocks += 1
    }

    Swag.require(pixelBlocks == 5)
    reader.close()
    window.image.release()
    expect host.app.loadState()
    Swag.require(window.image.width == 4200 and window.image.height == 4200)
    Swag.require(Hash.Crc32.compute(window.image.pixels.toSlice()) == expected)
}
