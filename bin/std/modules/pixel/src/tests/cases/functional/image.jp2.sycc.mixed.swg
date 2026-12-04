#global if #command == Swag.CompilerCommand.Test
#global private

using Core

// A 4:2:0 photograph with 6-bit Y, 8-bit Cb, 7-bit Cr and 5-bit alpha.
// The odd reference-grid origin gives the first row and column no chroma sample.
const Encoded = "AAAADGpQICANCocKAAAAFGZ0eXBqcDIgAAAAAGpwMiAAAABbanAyaAAAABZpaGRyAAAACQAAAAkABP8HAAAAAAAMYnBjYwUHBgQAAAAPY29scgEAAAAAABIAAAAiY2RlZgAEAAAAAAABAAEAAAACAAIAAAADAAMAAQAAAAABkGpwMmP/T/9RADIAAAAAAAwAAAAOAAAAAwAAAAUAAAAMAAAADgAAAAAAAAAAAAQFAQEHAgIGAgIEAQH/UgAMAAAAAQACBAQAAf9cAApAMDg4QDg4QP9dAAsBQEBISFBISFD/XQALAkA4QEBIQEBI/10ACwNAKDAwODAwOP9kACUAAUNyZWF0ZWQgYnkgT3BlbkpQRUcgdmVyc2lvbiAyLjUuM/+QAAoAAAAAAOgAAf+Tz5wgAkFvdcD4QQnA6CABz5AYEI7Tz6gSHyA4PkCAD82H9wyaKAu48n/AOgwDoMA+EEABCQOgEMA6CAMHw+EOfOEh8gQNxGcLTXmzCrGX18fOOh8guD5CABsbjC24bVhu1fuYjSqPLAbVeZr72R5gLh8ZTzXLhjy6rCifruJxwjjnwPkCQHwhwD4QwA+fg38DnD8OwZ/A+EOA6HAOhBBC3wZCfwq/z5x0+cfHzkADwzyMbWh8Q9AO9RlTvwOPXAhLMfkSa/0V+9r/fxnDVktxvvVOwhgNzBtyj0//2Q=="

#test
{
    let input = expect Base64.decode(Encoded)
    let image = expect Image.decode("mixed-sycc.jp2", input.toSlice())
    Swag.require(image.width == 9 and image.height == 9 and image.pixelFormat == .RGBA8)
    Swag.require(Hash.Crc32.compute(image.pixels.toSlice()) == 1675295970_u32)
}
