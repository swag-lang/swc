#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Errors

// A four-entry palette expands the lossless index component into RGB8.
// Entries beyond the palette are clipped to the last entry.
#test
{
    const Encoded  = "AAAADGpQICANCocKAAAAFGZ0eXBqcDIgAAAAAGpwMiAAAABbanAyaAAAABZpaGRyAAAABQAAAAkAAQcHAAAAAAAPY29scgEAAAAAABAAAAAacGNscgAEAwcHB/8RHyD/KQ9Y/39AAwAAABRjbWFwAAABAAAAAQEAAAECAAAAp2pwMmP/T/9RACkAAAAAAAkAAAAFAAAAAAAAAAAAAAAJAAAABQAAAAAAAAAAAAEHAQH/UgAMAAAAAQABBAQAAf9cAAdAQEhIUP9kACUAAUNyZWF0ZWQgYnkgT3BlbkpQRUcgdmVyc2lvbiAyLjUuM/+QAAoAAAAAADIAAf+Tz7QoCOctjEGvOJ2Kv8/AHgHRIA6IFY6uZwf1fwFZbIcBWBHl/9k="
    const Expected = "/xEfIP8pD1j/f0AD/xEff0ADf0ADf0AD/xEfD1j/f0AD/xEfIP8pD1j/f0ADf0ADIP8pD1j//xEfIP8pD1j/f0AD/xEff0ADf0ADf0AD/xEfD1j/f0AD/xEfIP8pD1j/f0ADf0ADIP8pD1j//xEfIP8pD1j/f0AD/xEff0ADf0ADf0AD/xEf"
    var source = expect Base64.decode(Encoded)
    let oracle = expect Base64.decode(Expected)
    let probe  = expect Image.decode("indexed.jp2", source.toSlice(), {decodePixels: false})
    Swag.require(probe.width == 9 and probe.height == 5 and probe.pixelFormat == .RGB8)
    Swag.require(probe.pixels.count == 0)
    let image = expect Image.decode("indexed.jp2", source.toSlice())
    Swag.require(Slice.equals(image.pixels.toSlice(), oracle.toSlice()))

    // First CMAP entry uses palette column zero. The fourth column is absent.
    source[114] = 3
    var error: Swag.Error
    discard catch Image.decode("indexed.jp2", source.toSlice()) into error
    Swag.require(error.value() is InvalidFormatError)
}

// A signed 12-bit palette column and two unsigned palette columns are reordered
// by CDEF. Alpha comes directly from a separate 8-bit codestream component.
#test
{
    const Encoded  = "AAAADGpQICANCocKAAAAFGZ0eXBqcDIgAAAAAGpwMiAAAACJanAyaAAAABZpaGRyAAAABQAAAAkAAgcHAAAAAAAPY29scgEAAAAAABAAAAAicGNscgAEAweLD//4AAEOIP////oPAAAwOX8H/wAqAAAAGGNtYXAAAAECAAABAAAAAQEAAQAAAAAAImNkZWYABAAAAAAAAwABAAAAAQACAAAAAgADAAEAAAAAANtqcDJj/0//UQAsAAAAAAAJAAAABQAAAAAAAAAAAAAACQAAAAUAAAAAAAAAAAACBwEBBwEB/1IADAAAAAEAAQQEAAH/XAAHQEBISFD/ZAAlAAFDcmVhdGVkIGJ5IE9wZW5KUEVHIHZlcnNpb24gMi41LjP/kAAKAAAAAABjAAH/k8+0KAjnLYxBrzidir/fgIAGy5mm9ju2SJhM3C0/4Qmvz8AeAdEgDogVjq5nB/V/AVlshwFYEeXH2g8/AIj8AYATtvICoHd3Gt+sMF/C0ycUUOEv1uv/2Q=="
    const Expected = "//8AAA4BnJwgIPd/+v+7uw8PCIA5MNraf3///yoA+fn//wAADgEYGH9///8qADc3f3///yoAVlZ/f///KgB1df//AAAOAZSUDw8IgDkwdXV/f///KgCUlP//AAAOAbOzICD3f/r/0tIPDwiAOTDx8X9///8qABAQf3///yoALy8gIPd/+v9OTg8PCIA5MG1t//8AAA4BTk4gIPd/+v9tbQ8PCIA5MIyMf3///yoAq6v//wAADgHKyn9///8qAOnpf3///yoACAh/f///KgAnJ///AAAOAUZGDw8IgDkwJyd/f///KgBGRv//AAAOAWVlICD3f/r/hIQPDwiAOTCjo39///8qAMLCf3///yoA4eEgIPd/+v8AAA8PCIA5MB8f//8AAA4BAAAgIPd/+v8fHw8PCIA5MD4+f3///yoAXV3//wAADgF8fH9///8qAJubf3///yoAurp/f///KgDZ2f//AAAOAfj4"
    let source = expect Base64.decode(Encoded)
    let oracle = expect Base64.decode(Expected)
    let image  = expect Image.decode("indexed-alpha.jp2", source.toSlice())
    Swag.require(image.width == 9 and image.height == 5 and image.pixelFormat == .RGBA16)
    Swag.require(Slice.equals(image.pixels.toSlice(), oracle.toSlice()))
}
