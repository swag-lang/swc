#global namespace Image
#global internal

func decodeBc6h(_: [*] const u8, _: bool, texels: [*] Math.Vector4)
{
    for index in 16
    {
        texels[index] = {0, 0, 0, 1}
    }
}

func decodeAstc(_: [*] const u8, _: bool, texels: [*] Math.Vector4)
{
    for index in 16
    {
        texels[index] = {0, 0, 0, 1}
    }
}
