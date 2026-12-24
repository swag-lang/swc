#global if #os == Swag.TargetOs.Windows
#global namespace Clipboard
#global public

using Core, Win32, Pixel

private var g_PngFormat: UINT

private func excludeFromClipboardHistory()->bool
{
    let format   = catch registerFormat("ExcludeClipboardContentFromMonitorProcessing") { return false; }
    let excluded = 1_u8
    return addNativeData(cast(UINT, format), Swag.makeSlice(ref excluded, 1))
}

// Publishes a copy of `bytes` under `fmt` on the clipboard the caller opened.
//
// The clipboard takes ownership only when publication succeeds. A failed transfer keeps
// ownership here, and the movable block is unlocked before either transfer or destruction.
private func addNativeData(fmt: UINT, bytes: [..] const u8)->bool
{
    let hglob = GlobalAlloc(GMEM_MOVEABLE | GMEM_ZEROINIT, bytes.count)
    if not hglob
    {
        return false
    }

    var transferred = false
    defer
    {
        if not transferred
        {
            discard GlobalFree(hglob)
        }
    }

    let buffer = cast(maybe [*] u8, GlobalLock(hglob))
    if not buffer
    {
        return false
    }

    Memory.copy(buffer, bytes.buffer, bytes.count)
    discard GlobalUnlock(hglob)
    transferred = SetClipboardData(fmt, hglob) != null
    return transferred
}

// Returns the clipboard format registered under `name`, registering it on first use.
//
// Every process that registers the same name receives the same format, which is how two
// applications agree on a private one. Fails when the system refuses the registration.
func registerFormat(name: string)->ValueFormat fail => try RegisterClipboardFormatA(name.buffer)

// Reports whether the clipboard holds data in format `fmt`.
func hasFormat(fmt: ValueFormat)->bool
{
    if g_Fake.enabled
    {
        return fakeFind(fmt) != null
    }

    if not OpenClipboard(GetDesktopWindow())
    {
        return false
    }

    defer discard CloseClipboard()

    return IsClipboardFormatAvailable(cast(UINT, fmt)) != 0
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

    if not OpenClipboard(GetDesktopWindow())
    {
        return false
    }

    defer discard CloseClipboard()

    if not IsClipboardFormatAvailable(cast(UINT, fmt))
    {
        return false
    }

    if not type
    {
        return true
    }

    let hglob = GetClipboardData(cast(UINT, fmt))
    let data  = cast(maybe [*] u8, GlobalLock(hglob))
    if not data
    {
        return false
    }

    defer discard GlobalUnlock(hglob)
    catch
    {
        let payload = try TypedPayload.decode(Swag.makeSlice(data, GlobalSize(hglob)))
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

    if not OpenClipboard(GetDesktopWindow())
    {
        return
    }

    defer discard CloseClipboard()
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

    if not OpenClipboard(GetDesktopWindow())
    {
        return result
    }

    defer discard CloseClipboard()

    if not IsClipboardFormatAvailable(cast(UINT, fmt))
    {
        return result
    }

    let hglob = GetClipboardData(cast(UINT, fmt))
    let data  = cast(maybe [*] u8, GlobalLock(hglob))
    if not data
    {
        return result
    }

    defer discard GlobalUnlock(hglob)
    catch
    {
        let payload = try TypedPayload.decode(Swag.makeSlice(data, GlobalSize(hglob)))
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

    if not OpenClipboard(GetDesktopWindow())
    {
        return false
    }

    defer discard CloseClipboard()

    return IsClipboardFormatAvailable(CF_DIB) != 0 or IsClipboardFormatAvailable(g_PngFormat) != 0
}

// Replaces the clipboard content with `image`, published as a device-independent bitmap and as PNG.
//
// Returns true when at least one image format reaches the clipboard. An invalid image clears it.
// With `remember` false, the contents are excluded from Windows clipboard history and synchronization.
#[Swag.Discardable]
func addImage(image: Image, remember = true)->bool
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

    if not OpenClipboard(GetDesktopWindow())
    {
        return false
    }

    defer discard CloseClipboard()
    if not EmptyClipboard() or not image.isValid()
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
    let pngAdded = pngError == null and addNativeData(g_PngFormat, png.toSlice())
    return bitmapAdded or pngAdded
}

// Returns a decoded copy of the clipboard image, or an invalid image when there is none.
//
// PNG is read in preference to the bitmap when both are offered. An image that fails to decode
// also answers an invalid image.
func getImage()->Image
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

    if not OpenClipboard(GetDesktopWindow())
    {
        return result
    }

    defer discard CloseClipboard()

    // PNG
    if IsClipboardFormatAvailable(g_PngFormat)
    {
        let hglob = GetClipboardData(g_PngFormat)
        if hglob
        {
            let size = GlobalSize(hglob)
            let pz   = cast(maybe [*] u8, GlobalLock(hglob))
            if not pz
            {
                return result
            }

            defer discard GlobalUnlock(hglob)
            return catch Png.decode(Swag.makeSlice(pz, size), {}) orelse Image{}
        }
    }

    // DIB
    if IsClipboardFormatAvailable(CF_DIB)
    {
        let hglob = GetClipboardData(CF_DIB)
        if hglob
        {
            let size = GlobalSize(hglob)
            let pz   = cast(maybe [*] u8, GlobalLock(hglob))
            if not pz
            {
                return result
            }

            defer discard GlobalUnlock(hglob)
            return catch Bmp.decode(Swag.makeSlice(pz, size), {}) orelse Image{}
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

    if not OpenClipboard(GetDesktopWindow())
    {
        return false
    }

    defer discard CloseClipboard()

    return IsClipboardFormatAvailable(CF_UNICODETEXT) != 0 or IsClipboardFormatAvailable(CF_TEXT) != 0
}

// Replaces the clipboard content with the files at `paths`, as the file explorer copies them.
//
// A paste in the file explorer copies the files; an application that accepts dropped files
// receives them as if they were dropped. Returns whether the paths were published.
// With `remember` false, Windows clipboard history and synchronization exclude the paths.
#[Swag.Discardable]
func setFiles(paths: [..] const String, remember = true)->bool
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

    if not OpenClipboard(GetDesktopWindow())
    {
        return false
    }

    defer discard CloseClipboard()
    if not EmptyClipboard() or (not remember and not excludeFromClipboardHistory())
    {
        return false
    }

    let hglob = buildHDrop(paths)
    if not hglob
    {
        return false
    }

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

    if not OpenClipboard(GetDesktopWindow())
    {
        return result
    }

    defer discard CloseClipboard()

    let hDrop = cast(HDROP, GetClipboardData(CF_HDROP))
    if not hDrop
    {
        return result
    }

    var buffer: Array!{u16}
    let count = DragQueryFileW(hDrop, Swag.U32.Max, null, 0)
    for i in count
    {
        let length = DragQueryFileW(hDrop, i, null, 0)
        if not length
        {
            continue
        }

        buffer.resize(length + 1)
        discard DragQueryFileW(hDrop, i, buffer.buffer, length + 1)
        result.add(Utf8.fromUtf16(Swag.makeSlice(buffer.storage(), cast(u64, length))))
    }

    return result
}

// Publishes `str` as clipboard text without removing the other formats.
//
// The UTF-8 text is stored as UTF-16 and as ANSI text in the system code page, replacing any
// text already there. Use [[Gui.Clipboard.setString]] for a standalone copy action.
func addString(str: string)
{
    writeString(str, false)
}

// Replaces the whole clipboard content with `str` as text.
//
// Use this for a standalone copy action, and [[Gui.Clipboard.addString]] to attach text to a
// value published under other formats. Nothing is written when the clipboard cannot be emptied.
func setString(str: string)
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

    if not OpenClipboard(GetDesktopWindow())
    {
        return
    }

    defer discard CloseClipboard()

    // Claim ownership before publishing a new copy, so older rich formats cannot win on paste.
    if replace and not EmptyClipboard()
    {
        return
    }

    let ansi = NativeText.encodeAnsi(str)
    if not ansi.isEmpty()
    {
        discard addNativeData(CF_TEXT, ansi.toSlice())
    }

    let wide = Utf16.toZeroTerminated(str)
    discard addNativeData(CF_UNICODETEXT, Swag.makeSlice(cast([*] const u8, wide.storage()), wide.count * 2))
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

    if not OpenClipboard(GetDesktopWindow())
    {
        return result
    }

    defer discard CloseClipboard()

    for format in [CF_UNICODETEXT, CF_TEXT]
    {
        if not IsClipboardFormatAvailable(format)
        {
            continue
        }

        let hglob = GetClipboardData(format)
        let data  = cast(maybe [*] u8, GlobalLock(hglob))
        if not data
        {
            continue
        }

        defer discard GlobalUnlock(hglob)
        let bytes = Swag.makeSlice(data, GlobalSize(hglob))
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

    if not OpenClipboard(GetDesktopWindow())
    {
        return
    }

    defer discard CloseClipboard()
    discard EmptyClipboard()
}

#init
{
    g_PngFormat = catch RegisterClipboardFormatA(("PNG").buffer) orelse 0
}
