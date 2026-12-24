#global private

using Core
using Viewers.Model

// The light options offer the last skies chosen, most recent first, each once.
#test
{
    g_ModelMemory = {}
    defer g_ModelMemory = {}
    for index in 7
    {
        rememberSky(Format.toString("/skies/sky%.hdr", index))
    }

    rememberSky("/skies/sky3.hdr")
    let recent = ref g_ModelMemory.recentSkies
    Swag.require(g_ModelMemory.sky == "/skies/sky3.hdr")
    Swag.require(recent.count == RecentSkyCount)
    Swag.require(recent[0] == "/skies/sky3.hdr" and
                 recent[1] == "/skies/sky6.hdr" and
                 recent[3] == "/skies/sky4.hdr" and
                 recent[4] == "/skies/sky2.hdr")
}

// Sky suffixes are recognized without depending on their filename casing.
#test
{
    let source = expect Path.absolute(Path.combine(testSourceRoot(), "..", "datas", "overcast-sky.hdr"))
    let target = Gui.Testing.tempFilePath("scope-uppercase-sky-", ".HDR")
    defer discard catch File.delete(target)

    let bytes = expect File.readAllBytes(source)
    expect File.writeAllBytes(target, bytes.toSlice())
    let image = expect readSky(target)
    Swag.require(image.width > 1 and image.height > 0)
}

// The packed panorama preserves the source radiance and metadata.
#test
{
    let source   = expect Path.absolute(Path.combine(testSourceRoot(), "..", "datas", "overcast-sky.hdr"))
    let expected = expect readSky(source)
    let actual   = expect builtInSky()

    Swag.require(actual.width == expected.width and actual.height == expected.height)
    Swag.require(actual.pixelFormat == expected.pixelFormat and actual.rowStride == expected.rowStride)
    Swag.require(actual.byteCount == expected.byteCount and actual.metadata.count == expected.metadata.count)
    Swag.require(Memory.compare(actual.pixels.storage(), expected.pixels.storage(), actual.byteCount) == 0)
    for index in actual.metadata.count
    {
        Swag.require(actual.metadata[index].opCompare(expected.metadata[index]) == 0)
    }
}
