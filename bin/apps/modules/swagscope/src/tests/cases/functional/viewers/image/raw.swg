#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Pixel, Gui, Viewers

func writeDngField(writer: *ByteStream, tag, fieldType: u16, count, value: u32)
{
    writer.writeLittleEndian(tag)
    writer.writeLittleEndian(fieldType)
    writer.writeLittleEndian(count)
    writer.writeLittleEndian(value)
}

// Writes a small red thumbnail and a larger blue preview. Both inherit the source orientation.
func writeOrientedDng(fileName: string, largeWidth = 120_s32, hasThumbnail = true)->u64
{
    var thumb = Image.create(24, 12, .RGB8)
    var large = Image.create(largeWidth, largeWidth / 2, .RGB8)
    thumb.fill(Color.fromArgb(Argb.Red))
    large.fill(Color.fromArgb(Argb.Blue))
    let thumbBytes = expect thumb.encodeToBytes("thumb.jpg")
    let largeBytes = expect large.encodeToBytes("large.jpg")

    const FirstDirectory = 8_u32
    const NextDirectory  = FirstDirectory + 2 + 4 * 12 + 4
    const ThumbOffset    = NextDirectory + 2 + 2 * 12 + 4
    let largeOffset = ThumbOffset + cast(u32, thumbBytes.count)
    var bytes: Array!{u8}
    var writer      = ByteStream.openWrite(ref bytes)
    writer.writeLittleEndian(0x4949_u16)
    writer.writeLittleEndian(42_u16)
    writer.writeLittleEndian(FirstDirectory)
    writer.writeLittleEndian(4_u16)
    writeDngField(ref writer, 274, 3, 1, 6)     // Orientation
    writeDngField(ref writer, 513, 4, 1, hasThumbnail ? ThumbOffset : 0)     // JPEGInterchangeFormat
    writeDngField(ref writer, 514, 4, 1, hasThumbnail ? cast(u32, thumbBytes.count) : 0)
    writeDngField(ref writer, 50706, 1, 4, 0x00000401)     // DNGVersion 1.4.0.0
    writer.writeLittleEndian(NextDirectory)
    writer.writeLittleEndian(2_u16)
    writeDngField(ref writer, 513, 4, 1, largeOffset)
    writeDngField(ref writer, 514, 4, 1, cast(u32, largeBytes.count))
    writer.writeLittleEndian(0_u32)
    writer.writeBytes(thumbBytes.toSlice())
    writer.writeBytes(largeBytes.toSlice())
    discard expect File.writeAllBytes(fileName, bytes.toSlice())
    return largeBytes.count
}

#test
{
    let fileName = Testing.tempFilePath("scope-camera-raw-", ".DNG")
    defer discard catch File.delete(fileName)
    let largeBytes = writeOrientedDng(fileName)

    let large = expect Picture.loadViewerImage(fileName)
    Swag.require(large.width == 60 and large.height == 120)
    Swag.require(large.pixelColor(10, 10).b > 240)

    let thumb = expect Picture.loadThumbnail(fileName, 16)
    Swag.require(thumb.width == 8 and thumb.height == 16)
    Swag.require(thumb.pixelColor(2, 2).r > 240)

    let tile = expect Picture.loadThumbnail(fileName, 48)
    Swag.require(tile.width == 12 and tile.height == 24)
    Swag.require(tile.pixelColor(2, 2).r > 240)

    var host: Testing.HeadlessHost
    host.setup(640, 420)
    var index  = createViewerPluginRegistry()
    let window = ViewerWindow.create(ref host.surfaceWnd, #move index)
    window.resize(640, 420)
    window.openFile(fileName)
    completeViewerWindowClassification(ref host, window)
    Swag.require(window.activeChoiceIndex < window.instances.count)
    Swag.require(window.choices[window.activeChoiceIndex].key == "image")
    let view = assume cast(*Picture.Panel, window.instances[window.activeChoiceIndex].view)
    completeViewerBackgroundLoad(ref host, ref view.load)
    Swag.require(view.failureReason.isEmpty() and view.facts.frames == 1)
    Swag.require(view.facts.width == "60" and view.facts.height == "120")
    let shown = unwrap view.imageView.picture()
    Swag.require(shown.pixelColor(10, 10).b > 240)

    var preview, orientation: String
    for ref row in view.information.rows
    {
        if row.field == .EmbeddedPreview
        {
            preview = row.value
        }

        if row.field == .SourceOrientation
        {
            orientation = row.value
        }
    }

    Swag.require(preview == Format.toString("JPEG · %", Format.byteSize(largeBytes)))
    Swag.require(orientation == "6")
}

#test
{
    let fileName = Testing.tempFilePath("scope-camera-raw-preview-", ".dng")
    defer discard catch File.delete(fileName)
    discard writeOrientedDng(fileName, 3000)

    let first = expect Picture.loadEarlyRawPreview(fileName)
    Swag.require(first.width == 12 and first.height == 24)
    Swag.require(first.pixelColor(2, 2).r > 240)

    let full = expect Picture.loadViewerImage(fileName)
    Swag.require(full.width == 1500 and full.height == 3000 and full.pixelColor(2, 2).b > 240)

    discard writeOrientedDng(fileName, 3000, hasThumbnail: false)
    let reduced = expect Picture.loadEarlyRawPreview(fileName)
    Swag.require(reduced.width == 375 and reduced.height == 750)
    Swag.require(reduced.pixelColor(2, 2).b > 240)
}

#test
{
    if not Swag.workerCount()
    {
        return
    }

    var host: Testing.HeadlessHost
    host.setup(640, 420)
    var entered = Sync.Event.create()
    var release = Sync.Event.create()
    var load: Viewer.BackgroundLoad!{u32}
    load.start(func|ref entered, ref release|()->u32 fail
    {
        entered.signal()
        discard try release.waitFor(5_s)
        return 1
    },
               ref host.root)
    Swag.require(expect entered.waitFor(5_s))

    let retired = load.retire()
    let pending = load.isPending()
    release.signal()
    load.task.wait()
    var notification = TaskEvent{task: ref load.task}
    Swag.require(not retired and pending and not load.claim(ref notification))
    Swag.require(load.retire() and not load.isPending())
}
