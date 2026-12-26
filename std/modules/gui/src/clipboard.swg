#global namespace Clipboard

using Core, Serialization

// Identifies a clipboard format, as returned by [[Gui.Clipboard.registerFormat]].
public alias ValueFormat = u64

var g_ValueFormat: ValueFormat

// Copies `text` in place of the clipboard content, and reports whether there was any to copy.
func copyText(text: string)->bool
{
    if not text.count
    {
        return false
    }

    setString(text)
    return true
}

// Publishes the value `value` points to, of type `type`, on the clipboard.
//
// A `string` or a [[Core.String]] is published as text through [[Gui.Clipboard.addString]], and a
// [[Pixel.Image]] replaces the clipboard content through [[Gui.Clipboard.addImage]]. Any other type
// is serialized with [[Core.Serialization.TagBin]] and published through
// [[Gui.Clipboard.addTypedData]] with the fingerprint of `type`, so only a reader asking for that
// same type finds it.
public func addTypedValue(value: *void, type: typeinfo)
{
    switch type
    {
    case string:
        return addString(deref cast(*const string, value))

    case Core.String:
        return addString(cast(*const Core.String, value).toString())

    case Pixel.Image:
        discard addImage(deref cast(*const Pixel.Image, value))
        return
    }

    let payload = catch encodeValue(value, type) orelse {}
    addTypedData(g_ValueFormat, type, payload.toSlice())
}

// Reports whether the clipboard holds a value compatible with `type`.
//
// Text is compatible with `string` and [[Core.String]], and an image with [[Pixel.Image]]. Any
// other type needs a payload that [[Gui.Clipboard.addTypedValue]] published for that same type.
public func hasTypedValue(type: typeinfo)->bool
{
    switch type
    {
    case string, Core.String: return hasString()
    case Pixel.Image:         return hasImage()
    }

    return hasTypedData(g_ValueFormat, type)
}

// Reads the clipboard value into the storage `value` points to, of type `type`, and reports whether it succeeded.
//
// The storage must be initialized, because the value it holds is replaced. A [[Core.String]]
// receives the clipboard text and a [[Pixel.Image]] the clipboard image. Any other type is decoded
// from a payload that [[Gui.Clipboard.addTypedValue]] published for that same type.
// A `string` is not supported and answers `false`.
public func getTypedValue(value: *void, type: typeinfo)->bool
    where ends value
{
    if not hasTypedValue(type)
    {
        return false
    }

    switch type
    {
    case Core.String:
        deref cast(*Core.String, value) = getString()
        return true

    case Pixel.Image:
        deref cast(*Pixel.Image, value) = getImage()
        return true
    }

    let data = getTypedData(g_ValueFormat, type)

    catch
    {
        try decodeValue(data.toSlice(), value, type)
    }
    {
        return false
    }

    return true
}

#init
{
    g_ValueFormat = catch registerFormat("Swag.Clipboard.TypeValue") orelse 0
}
