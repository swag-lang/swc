#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Errors

const NativeJp2Gray = "/0//UQApAAAAAAAFAAAAAwAAAAAAAAAAAAAABQAAAAMAAAAAAAAAAAABDwEB/1IADAAAAAEAAQQEAAH/XAAHQICIiJD/ZAAlAAFDcmVhdGVkIGJ5IE9wZW5KUEVHIHZlcnNpb24gMi41LjT/kAAKAAAAAAAgAAH/k9/4kGgHzBmJi8vSNqpZ+s1tgP/Z"

#test
{
    let bytes  = expect Base64.decode(NativeJp2Gray)
    let stream = expect Jp2.readStream(bytes.toSlice(), {})
    Swag.require(stream.geometry.canvas.width() == 5 and stream.geometry.canvas.height() == 3)
    Swag.require(stream.geometry.count == 1 and stream.geometry.precisions[0] == 16)
    Swag.require(stream.coding.reversible and stream.coding.layers == 1)
    var input = Jp2.Cursor{stream.bytes, stream.tilesOffset}
    let tile  = expect Jp2.readTilePart(ref input, ref stream)
    Swag.require(tile.index == 0 and tile.data.count != 0)
    Swag.require((expect input.marker()) == 0xFFD9 and not input.remaining())

    var error: Swag.Error
    discard catch Jp2.readStream(bytes.toSlice(), {maxInputBytes: 32}) into error
    Swag.require(error.value() is UnsupportedFormatError)
    discard catch Jp2.readStream(bytes.toSlice()[until bytes.count / 2], {}) into error
    Swag.require(error.value() is InvalidFormatError)
}
