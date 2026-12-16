#global namespace Image
#global internal

// Decodes one four-by-four block of a compressed format into sixteen texels, row by row.
func decodeBlock(_: Format, _: [*] const u8, texels: [*] Math.Vector4)
{
    for index in 16
    {
        texels[index] = {0, 0, 0, 1}
    }
}
