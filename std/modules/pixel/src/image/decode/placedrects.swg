#global #[Swag.StrictSafety]
#global internal

using Swag, Core, Core.Errors

// Returns the rectangles where a file puts the parts of a picture, for the turns of a loop that decodes them. Fails with `message` when two
// of them meet, or when one leaves the rows of `values`.
func placeRects!{T}(values: [..] T, stride: u64, places: [..] const Swag.Rect2, message: string)->Swag.Rects!{T} fail
    where result from values
{
    catch { return try Swag.rectsOf(values, stride, places) } as e
    {
        fail InvalidFormatError{message}
    }
}
