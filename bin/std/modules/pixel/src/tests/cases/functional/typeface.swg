#global if #command == Swag.CompilerCommand.Test

using Swag, Core

private func checkTypeFaceCreation(name: string, bytes: [..] const u8) fail { discard try TypeFace.create(name, bytes) }

// A rejected face must not try to destroy the uninitialized native face during failure cleanup.
#test
{
    const truncated: [4] u8 = [0, 1, 0, 0]
    var loadErrorOutcome: Swag.Error
    catch checkTypeFaceCreation("pixel-test-truncated-font", truncated) into loadErrorOutcome
    let loadError = loadErrorOutcome.value()
    Swag.require(loadError != null)
}

// A typeface remains usable after its caller releases the source bytes: TrueType.Face owns the
// only retained copy, so the Pixel cache does not need to keep the complete font a second time.
#test
{
    var bytes = expect File.readAllBytes(getTestFixturePath("segoe-ui.ttf"))
    let face  = expect TypeFace.create("pixel-test-owned-font-bytes", bytes.toSlice())
    bytes.fill(0)
    bytes.free()

    Swag.require((face.familyName()).count != 0)
    let bitmap = expect face.renderGlyph('A', 16, false)
    Swag.require(bitmap.width != 0)
}
