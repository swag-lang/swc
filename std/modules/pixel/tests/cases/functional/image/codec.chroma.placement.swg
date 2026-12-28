#global private

using Core

#test
{
    for order in [false, true]
    {
        let bytes = syntheticChromaDds(order)
        let native = expect Image.decode("packed.dds", bytes, {yuvPlacement: .Cpu})
        let actual = expect Image.decode("packed.dds", bytes, {yuvPlacement: .Auto})
        Swag.require(actual.width == 13 and actual.height == 9 and actual.pixelFormat == .RGB8)
        Swag.require(Slice.equals(actual.pixels.toSlice(), native.pixels.toSlice()))
        let decoded = expect Image.decode("packed.dds", bytes, {decodePixels: false, yuvPlacement: .Gpu})
        Swag.require(decoded.width == 13 and decoded.height == 9 and decoded.pixels.isEmpty())
    }
    let yuy2 = syntheticChromaDds(true)
    let uyvy = syntheticChromaDds(false)
    let first = expect Image.decode("packed.dds", yuy2)
    let second = expect Image.decode("packed.dds", uyvy)
    Swag.require(Slice.equals(first.pixels.toSlice(), second.pixels.toSlice()))

    var rejected: Swag.Error
    discard catch Image.decode("packed.dds", yuy2[until yuy2.count - 1], {yuvPlacement: .Gpu}) into rejected
    Swag.require(rejected.value() is Errors.InvalidFormatError)
}
