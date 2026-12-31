#global #[Swag.StrictSafety]
#global private

using Core, Core.Errors

#test
{
    let east = expect Prism.Environment.daylightImage({1, 0.5, 0})
    let west = expect Prism.Environment.daylightImage({-1, 0.5, 0})
    Swag.require(east.isValid() and east.pixelFormat == .RGBF32 and east.width == 2 * east.height)
    Swag.require(not Slice.equals(east.pixels.toSlice(), west.pixels.toSlice()))
    requireError(try Prism.Environment.daylightImage({0, -1, 0}), BadParameterError)
}
