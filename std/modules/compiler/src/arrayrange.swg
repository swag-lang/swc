#global #[Swag.StrictSafety]
#global internal

using Core

// Returns `count` elements of `array` from `first` on. Unlike a slice of the array, it can be empty.
func rangeOf!{T}(array: *const Array!{T}, first, count: u64)->[..] const T
    where result from array.buffer
    where never writes
{
    if count == 0
    {
        return []
    }

    return array.toSlice()[first until first + count]
}
