#global if #os == Swag.TargetOs.Windows
#global #[Swag.StrictSafety]
#global namespace Clipboard
#global public

using Core, Win32, Pixel

// Returns the format under which PNG images are shared, or zero when the system refuses it.
private func pngFormat()->UINT => cast(UINT, catch registerFormat("PNG") orelse 0)

// The calls of the system. The clipboard belongs to the desktop, and only one window at a time opens it.

private func openClipboard()->bool
{
    #[Swag.Trusted("The desktop window exists as long as the session, and the system keeps no address of this process")]
    return OpenClipboard(GetDesktopWindow()) != 0
}

private func closeClipboard()
{
    #[Swag.Trusted("Closes what this thread opened, and takes no address")]
    discard CloseClipboard()
}

private func emptyClipboard()->bool
{
    #[Swag.Trusted("Frees the data that the system owns, and takes no address")]
    return EmptyClipboard() != 0
}

private func isOffered(format: UINT)->bool
{
    #[Swag.Trusted("Reads a number and takes no address")]
    return IsClipboardFormatAvailable(format) != 0
}

// Returns the block of the open clipboard under `format`, or null. The clipboard owns it.
private func clipboardBlock(format: UINT)->HANDLE
{
    #[Swag.Trusted("Gives a handle that the clipboard keeps, and takes no address")]
    return GetClipboardData(format)
}

// Returns the number of paths that a dropped list holds for `Swag.U32.Max`, else the length of the path at `index`.
private func droppedLength(hDrop: HDROP, index: UINT)->UINT
{
    #[Swag.Trusted("Without a buffer, the system only gives a number")]
    return DragQueryFileW(hDrop, index, null, 0)
}

// Writes the path at `index`, and the zero that ends it, in `buffer`.
private func droppedPath(hDrop: HDROP, index: UINT, buffer: [..] u16)
{
    #[Swag.Trusted("The system writes no more than the count of places that the slice has")]
    discard DragQueryFileW(hDrop, index, buffer.buffer, cast(UINT, buffer.count))
}

// Returns the bytes of a movable block, which stay in place until [[unlockBlock]], or null when the system refuses.
private func lockBlock(hglob: HANDLE)->maybe [..] const u8
{
    #[Swag.Trusted("A locked block does not move, has the size the system tells, and a wrong handle gives null. Each caller reads it before it unlocks")]
    {
        let data = cast(maybe [*] const u8, GlobalLock(hglob))
        if not data
        {
            return null
        }

        return Swag.makeSlice(data, GlobalSize(hglob))
    }
}

private func unlockBlock(hglob: HANDLE)
{
    #[Swag.Trusted("Undoes one lock of the block, and takes no address")]
    discard GlobalUnlock(hglob)
}

private func excludeFromClipboardHistory()->bool
{
    let format   = catch registerFormat("ExcludeClipboardContentFromMonitorProcessing") { return false }
    let excluded = [cast(u8, 1)]
    return addNativeData(cast(UINT, format), excluded)
}

private func allocBlock(size: u64)->HGLOBAL
{
    #[Swag.Trusted("Asks for a block of the given size, and takes no address")]
    return GlobalAlloc(GMEM_MOVEABLE | GMEM_ZEROINIT, size)
}

// Publishes a copy of `bytes` under `fmt` on the clipboard the caller opened.
//
// The clipboard takes ownership only when publication succeeds. A failed transfer keeps
// ownership here, and the movable block is unlocked before either transfer or destruction.
private func addNativeData(fmt: UINT, bytes: [..] const u8)->bool
{
    let hglob = allocBlock(bytes.count)
    if not hglob
    {
        return false
    }

    #[Swag.Trusted("The block has 'bytes.count' bytes, which are copied while it is locked. It is freed here unless the clipboard takes it")]
    {
        let buffer = cast(maybe [*] u8, GlobalLock(hglob))
        if buffer
        {
            Memory.copy(buffer, bytes.buffer, bytes.count)
            discard GlobalUnlock(hglob)
            if SetClipboardData(fmt, hglob) != null
            {
                return true
            }
        }

        discard GlobalFree(hglob)
        return false
    }
}

// Returns the clipboard format registered under `name`, registering it on first use.
//
// Every process that registers the same name receives the same format, which is how two
// applications agree on a private one. Fails when the system refuses the registration.
func registerFormat(name: string)->ValueFormat fail
{
    let wide = Utf16.toZeroTerminated(name)
    #[Swag.Trusted("The system reads the name up to the zero that ends it, and keeps no address")]
    return try RegisterClipboardFormatW(wide.buffer)
}

// Reports whether the clipboard holds data in format `fmt`.
func hasFormat(fmt: ValueFormat)->bool
{
    if g_Fake.enabled
    {
        return fakeFind(fmt) != null
    }

    if not openClipboard()
    {
        return false
    }

    defer closeClipboard()

    return isOffered(cast(UINT, fmt))
}

// Reports whether the clipboard holds a payload under `fmt` that matches `type`.
//
// A `null` `type` only asks whether `fmt` is present. Otherwise the payload must have been
// published by [[Gui.Clipboard.addTypedData]] with the fingerprint of `type`.
func hasTypedData(fmt: ValueFormat, type: maybe typeinfo)->bool
{
    if g_Fake.enabled
    {
        let entry = fakeFind(fmt)
        if not entry
        {
            return false
        }

        return not type or entry.crc == type.crc
    }

    if not openClipboard()
    {
        return false
    }

    defer closeClipboard()

    if not isOffered(cast(UINT, fmt))
    {
        return false
    }

    if not type
    {
        return true
    }

    let hglob = clipboardBlock(cast(UINT, fmt))
    let data  = lockBlock(hglob)
    if not data
    {
        return false
    }

    defer unlockBlock(hglob)
    catch
    {
        let payload = try TypedPayload.decode(data)
        return payload.matches(type)
    }

    return false
}

// Publishes a copy of `data` under `fmt`, tagged with the fingerprint of `type`, without clearing the other formats.
//
// A payload already stored under `fmt` is replaced. A `null` `type` stores no fingerprint, so
// only a query with a `null` type finds the payload.
func addTypedData(fmt: ValueFormat, type: maybe typeinfo, data: [..] const u8)
{
    if g_Fake.enabled
    {
        return fakeAddTypedData(fmt, type, data)
    }

    if not openClipboard()
    {
        return
    }

    defer closeClipboard()
    let payload = TypedPayload{crc: type ? type.crc : 0, data: data}
    let bytes   = payload.encode()
    discard addNativeData(cast(UINT, fmt), bytes.toSlice())
}

// Returns a copy of the payload stored under `fmt`, or an empty array when none matches `type`.
//
// Matching follows [[Gui.Clipboard.hasTypedData]], except that the payload must also have been
// published by [[Gui.Clipboard.addTypedData]] when `type` is `null`.
func getTypedData(fmt: ValueFormat, type: maybe typeinfo)->Array!{u8}
{
    if g_Fake.enabled
    {
        return fakeGetTypedData(fmt, type)
    }

    var result: #returntype

    if not openClipboard()
    {
        return result
    }

    defer closeClipboard()

    if not isOffered(cast(UINT, fmt))
    {
        return result
    }

    let hglob = clipboardBlock(cast(UINT, fmt))
    let data  = lockBlock(hglob)
    if not data
    {
        return result
    }

    defer unlockBlock(hglob)
    catch
    {
        let payload = try TypedPayload.decode(data)
        if payload.matches(type) and payload.data
        {
            result.add(payload.data)
        }
    }

    return result
}

// Reports whether the clipboard offers an image, as a device-independent bitmap or as PNG.
//
// Nothing is decoded, so [[Gui.Clipboard.getImage]] can still answer an invalid image.
func hasImage()->bool
{
    if g_Fake.enabled
    {
        return g_Fake.hasImg
    }

    if not openClipboard()
    {
        return false
    }

    defer closeClipboard()

    return isOffered(CF_DIB) or isOffered(pngFormat())
}

// Replaces the clipboard content with `image`, published as a device-independent bitmap and as PNG.
//
// Returns true when at least one image format reaches the clipboard. An invalid image clears it.
// With `remember` false, the contents are excluded from Windows clipboard history and synchronization.
#[Swag.Discardable]
func addImage(image: Image, remember = true)->bool
    where ends g_Fake
{
    // Mirrors the OS path below: adding an image empties the clipboard first.
    if g_Fake.enabled
    {
        fakeClear()
        if not image.isValid()
        {
            return false
        }

        g_Fake.hasImg = true
        g_Fake.img    = Image.create(image.width, image.height, image.pixelFormat, image.pixels.toSlice(), image.alphaMode)
        g_Fake.img.setColorEncoding(image.colorEncoding)
        return true
    }

    if not openClipboard()
    {
        return false
    }

    defer closeClipboard()
    if not emptyClipboard() or not image.isValid()
    {
        return false
    }

    if not remember and not excludeFromClipboardHistory()
    {
        return false
    }

    // Pixel owns DIB channel ordering, row padding, and straight-alpha conversion.
    var dibErrorOutcome: Swag.Error
    var dib: #decltype(expect Bmp.encodeToBytes(image, Bmp.EncodeOptions{fileHeader: false}))
    catch { dib = try Bmp.encodeToBytes(image, Bmp.EncodeOptions{fileHeader: false}) } into dibErrorOutcome
    let dibError    = dibErrorOutcome.value()
    let bitmapAdded = dibError == null and addNativeData(CF_DIB, dib.toSlice())

    var pngErrorOutcome: Swag.Error
    var png: #decltype(expect Png.encodeToBytes(image, Png.EncodeOptions{compressionLevel: .NoCompression}))
    catch { png = try Png.encodeToBytes(image, Png.EncodeOptions{compressionLevel: .NoCompression}) } into pngErrorOutcome
    let pngError = pngErrorOutcome.value()
    let pngAdded = pngError == null and addNativeData(pngFormat(), png.toSlice())
    return bitmapAdded or pngAdded
}

// Returns a decoded copy of the clipboard image, or an invalid image when there is none.
//
// PNG is read in preference to the bitmap when both are offered. An image that fails to decode
// also answers an invalid image.
func getImage()->Image
    where waits
{
    var result: #returntype

    if g_Fake.enabled
    {
        if g_Fake.hasImg
        {
            result = g_Fake.img
        }

        return result
    }

    if not openClipboard()
    {
        return result
    }

    defer closeClipboard()

    // PNG
    let pngId = pngFormat()
    if isOffered(pngId)
    {
        let hglob = clipboardBlock(pngId)
        if hglob
        {
            let data = lockBlock(hglob)
            if not data
            {
                return result
            }

            defer unlockBlock(hglob)
            return catch Png.decode(data, {}) orelse Image{}
        }
    }

    // DIB
    if isOffered(CF_DIB)
    {
        let hglob = clipboardBlock(CF_DIB)
        if hglob
        {
            let data = lockBlock(hglob)
            if not data
            {
                return result
            }

            defer unlockBlock(hglob)
            return catch Bmp.decode(data, {}) orelse Image{}
        }
    }

    return result
}

// Reports whether the clipboard contains text.
func hasString()->bool
{
    if g_Fake.enabled
    {
        return g_Fake.hasStr
    }

    if not openClipboard()
    {
        return false
    }

    defer closeClipboard()

    return isOffered(CF_UNICODETEXT) or isOffered(CF_TEXT)
}

// Replaces the clipboard content with the files at `paths`, as the file explorer copies them.
//
// A paste in the file explorer copies the files; an application that accepts dropped files
// receives them as if they were dropped. Returns whether the paths were published.
// With `remember` false, Windows clipboard history and synchronization exclude the paths.
#[Swag.Discardable]
func setFiles(paths: [..] const String, remember = true)->bool
    where ends g_Fake
{
    if g_Fake.enabled
    {
        fakeClear()
        for path in paths
        {
            g_Fake.files.add(deref path)
        }

        return true
    }

    if not openClipboard()
    {
        return false
    }

    defer closeClipboard()
    if not emptyClipboard() or (not remember and not excludeFromClipboardHistory())
    {
        return false
    }

    let hglob = buildHDrop(paths)
    if not hglob
    {
        return false
    }

    #[Swag.Trusted("The clipboard takes the block, which nothing else holds, or it is freed here")]
    if SetClipboardData(CF_HDROP, hglob) == null
    {
        discard GlobalFree(hglob)
        return false
    }

    return true
}

// Returns the paths of the files the clipboard holds, empty when it holds none.
func getFiles()->Array!{String}
{
    var result: #returntype
    if g_Fake.enabled
    {
        result = g_Fake.files
        return result
    }

    if not openClipboard()
    {
        return result
    }

    defer closeClipboard()

    let hDrop = cast(HDROP, clipboardBlock(CF_HDROP))
    if not hDrop
    {
        return result
    }

    var buffer: Array!{u16}
    let count = droppedLength(hDrop, Swag.U32.Max)
    for i in count
    {
        let length = droppedLength(hDrop, i)
        if not length
        {
            continue
        }

        buffer.resize(length + 1)
        droppedPath(hDrop, i, buffer.toSlice())
        result.add(Utf8.fromUtf16(buffer[until length]))
    }

    return result
}

// Publishes `str` as clipboard text without removing the other formats.
//
// The UTF-8 text is stored as UTF-16 and as ANSI text in the system code page, replacing any
// text already there. Use [[Gui.Clipboard.setString]] for a standalone copy action.
func addString(str: string)
    where ends g_Fake
{
    writeString(str, false)
}

// Replaces the whole clipboard content with `str` as text.
//
// Use this for a standalone copy action, and [[Gui.Clipboard.addString]] to attach text to a
// value published under other formats. Nothing is written when the clipboard cannot be emptied.
func setString(str: string)
    where ends g_Fake
{
    writeString(str, true)
}

private func writeString(str: string, replace: bool)
{
    if g_Fake.enabled
    {
        if replace
        {
            fakeClear()
        }

        g_Fake.hasStr = true
        g_Fake.str    = str
        return
    }

    if not openClipboard()
    {
        return
    }

    defer closeClipboard()

    // Claim ownership before publishing a new copy, so older rich formats cannot win on paste.
    if replace and not emptyClipboard()
    {
        return
    }

    let ansi = NativeText.encodeAnsi(str)
    if not ansi.isEmpty()
    {
        discard addNativeData(CF_TEXT, ansi.toSlice())
    }

    let wide = Utf16.toZeroTerminated(str)
    discard addNativeData(CF_UNICODETEXT, Slice.asBytes(wide.toSlice()))
}

// Returns the clipboard text converted to UTF-8, or an empty string when there is none.
//
// UTF-16 text is read in preference to ANSI text when both are offered.
func getString()->String
{
    var result: #returntype

    if g_Fake.enabled
    {
        if g_Fake.hasStr
        {
            result = g_Fake.str
        }

        return result
    }

    if not openClipboard()
    {
        return result
    }

    defer closeClipboard()

    for format in [CF_UNICODETEXT, CF_TEXT]
    {
        if not isOffered(format)
        {
            continue
        }

        let hglob = clipboardBlock(format)
        let bytes = lockBlock(hglob)
        if not bytes
        {
            continue
        }

        defer unlockBlock(hglob)
        return format == CF_UNICODETEXT ? NativeText.decodeUnicode(bytes) : NativeText.decodeAnsi(bytes)
    }

    return result
}

// Removes every format from the clipboard.
func clear()
{
    if g_Fake.enabled
    {
        fakeClear()
        return
    }

    if not openClipboard()
    {
        return
    }

    defer closeClipboard()
    discard emptyClipboard()
}
