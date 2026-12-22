#global private

using Core, Gui, Viewers

// One extension names TypeScript sources and MPEG transport streams, and the bytes decide.
#test
{
    let registry = createViewerPluginRegistry()
    let clip     = scopeTestFixturePath("ts/mpeg2-clip.ts")
    let source   = scopeTestFixturePath("ts/area.ts")
    Swag.require(registry.choices(clip)[0].key == "video")
    Swag.require(registry.choices(source)[0].key == "code")
    Swag.require(registry.previewReader(clip, clip, "") == "video")
    Swag.require(registry.previewReader(source, source, "") == "code")
}
