#global private

using Core, Pixel, Gui, Viewers

// Read and navigate bytes beyond 4 GiB without keeping the gap in memory.
#[Swag.TestTag("stress")]
#test
{
    let file = Testing.tempFilePath("scope-hex-sparse-", ".bin")
    defer discard catch File.delete(file)
    const FarOffset = 0x1_0000_0100_u64
    scope
    {
        #static if #os == Swag.TargetOs.Windows
        {
            scope
            {
                // NTFS otherwise allocates and zeroes the gap when the file grows.
                let path   = Utf16.toZeroTerminated(file)
                let handle = expect Win32.CreateFileW(path.buffer, Win32.GENERIC_WRITE, 0, null, Win32.CREATE_NEW, Win32.FILE_ATTRIBUTE_NORMAL, null)
                defer Win32.CloseHandle(handle)
                var returned: Win32.DWORD
                let sparse = Win32.DeviceIoControl(handle, Win32.FSCTL_SET_SPARSE, null, 0, null, 0, ref returned, null)
                Swag.require(sparse != 0)
            }
        }

        let mode: File.FileMode = #os == Swag.TargetOs.Windows ? .Open : .CreateNew
        var stream = expect File.open(file, mode, .ReadWrite, .Zero)
        expect stream.writeAll([0x41_u8, 0x42_u8])
        expect stream.seek(.Begin, FarOffset)
        expect stream.writeAll([0xDE_u8, 0xAD_u8, 0xBE_u8, 0xEF_u8])
    }

    var host: Testing.HeadlessHost
    host.setup(900, 600)
    let view = hexTestViewer(ref host, file, 900, 560)
    let grid = view.grid
    Swag.require(grid.doc.fileSize == FarOffset + 4 and grid.offsetDigits == 16)
    Swag.require(grid.goToTypedOffset("0x100000100") and grid.caret == FarOffset)
    settleHexWindow(ref host, grid)
    var image = host.render(view)
    Swag.require(image.isValid())
    Swag.require(grid.doc.byteAt(grid.caret) == 0xDE)
    Swag.require(grid.doc.window.count <= Hex.WindowSize)
    Swag.require(grid.doc.windowStart <= FarOffset and
                 grid.doc.windowStart + grid.doc.window.count > 0x1_0000_0000)

    host.focus(grid)
    host.keyPress(.End, .Control)
    settleHexWindow(ref host, grid)
    Swag.require(grid.caret == FarOffset + 3 and grid.doc.byteAt(grid.caret) == 0xEF)
    image = host.render(view)
    Swag.require(image.isValid())
    Swag.require(grid.scroll.scrollSize.y <= Hex.ScrollSpan)
}
