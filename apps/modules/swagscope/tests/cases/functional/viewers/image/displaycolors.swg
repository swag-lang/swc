#global private

using Core, Pixel, Gui, Viewers

// The third of eight Display P3 patches, as the file stores it and as sRGB shows it.
const Stored = Color.fromRgb(0xC8, 0x3C, 0x28)
const Shown  = Color.fromRgb(0xD9, 0x2A, 0x17)

func isNear(one, two: Color)->bool =>
    Math.abs(cast(s32, one.r) - two.r) <= 2 and
    Math.abs(cast(s32, one.g) - two.g) <= 2 and
    Math.abs(cast(s32, one.b) - two.b) <= 2

// Opens a picture and reads its third patch as the pointer and the commands do.
func checkPicture(path: string, isConverted, isRegional: bool)
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, path, false)
    defer host.shutdown()
    let view = assume cast(*Picture.Panel, window.currentView)
    Swag.require(view.failure.kind == .None and view.imageView.hasPicture())
    Swag.require((view.imageView.picture() == null) == isRegional)

    host.moveMouse(view.imageView.surfaceRect().center())
    host.finishAnimations()
    let slot = view.probeLabel
    Swag.require(Utf8.contains(slot.text(), "#") and Utf8.endsWith(slot.text(), " sRGB") == isConverted, slot.text())
    Swag.require(Math.ceil(slot.itf.measureContent({}).x) <= slot.surfaceRect().width)

    let expected = isConverted ? mediaInfoStrings().colorsConverted : mediaInfoStrings().colorsStored
    var found    = false
    for ref row in view.information.rows where row.name == mediaInfoStrings().iccProfile
    {
        found = Utf8.endsWith(row.value, expected[1 to])
    }

    Swag.require(found)
    if isRegional
    {
        return
    }

    let picture = unwrap view.imageView.picture()
    let patch   = picture.width / 8
    Swag.require(isNear(picture.pixelColor(patch * 2 + patch / 2, picture.height / 2), isConverted ? Shown : Stored))
}

// Pictures in Display P3 show their sRGB colors in the viewer and in thumbnails, and say so where a color is read.
#test
{
    for name in ["jpg/icc-p3.jpg", "tif/icc-p3.tif"]
    {
        let path = scopeTestFixturePath(name)
        checkPicture(path, true, false)
        for side in [8_u32, 64]
        {
            let thumbnail = expect Picture.loadThumbnail(path, side)
            let patch     = thumbnail.width / 8
            Swag.require(isNear(thumbnail.pixelColor(patch * 2 + patch / 2, 0), Shown) or side == 8, name)
        }

        // Another reader still finds the samples of the file.
        Swag.require(isNear((expect Image.load(path)).pixelColor(20, 4), Stored))
    }
}

// A large picture that is read by regions converts each of them.
#test
{
    let source = expect Image.load(scopeTestFixturePath("tif/icc-p3.tif"))
    var large  = source.resized(6400, 800)
    large.metadata = source.metadata
    let path = Testing.tempFilePath("scope-regional-p3-", ".tif")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, expect large.encode(path))
    checkPicture(path, true, true)

    let thumbnail = expect Picture.loadThumbnail(path, 256)
    Swag.require(isNear(thumbnail.pixelColor(80, 10), Shown))
}

// A profile that cannot be used leaves the samples, and the information says so.
#test
{
    var image = expect Image.load(scopeTestFixturePath("tif/icc-p3.tif"))
    for ref record in image.metadata
    {
        // The red tone curve loses its type.
        let bytes = record.value.toSlice()
        for index in bytes.count - 4 where cast(string, bytes[index until index + 4]) == "para"
        {
            record.value[index] = 'x'
        }
    }

    let path = Testing.tempFilePath("scope-damaged-p3-", ".tif")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, expect image.encode(path))
    checkPicture(path, false, false)
}
