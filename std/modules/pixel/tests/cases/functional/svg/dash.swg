#global #[Swag.StrictSafety]
#global private

using Swag, Core

// The expected pixels are those that Chromium paints.

// Dashes keep their authored lengths, whatever the length of the path.
#test
{
    const Source = """
        <svg xmlns='http://www.w3.org/2000/svg' width='215' height='60' fill='none' stroke='red' stroke-width='8' stroke-dasharray='12 6'>\
        <path d='M5 10H215'/><rect x='5' y='24' width='30' height='30'/><path d='M60 25H215' stroke-dashoffset='9'/>\
        <circle cx='85' cy='45' r='10' stroke-width='4'/></svg>
        """

    const Expected: [?] ExpectedPixel = [
        {7,   10, 0xFFFF0000},
        {15,  10, 0xFFFF0000},
        {19,  10, 0x00000000},
        {25,  10, 0xFFFF0000},
        {187, 10, 0xFFFF0000},
        {195, 10, 0xFFFF0000},
        {199, 10, 0x00000000},
        {205, 10, 0xFFFF0000},
        {7,   24, 0xFFFF0000},
        {20,  24, 0x00000000},
        {26,  24, 0xFFFF0000},
        {33,  24, 0xFFFF0000},
        {35,  45, 0x00000000},
        {62,  25, 0xFFFF0000},
        {67,  25, 0x00000000},
        {74,  25, 0xFFFF0000},
        {95,  47, 0xFFFF0000},
        {94,  49, 0xFFFF0000},
        {77,  51, 0xFFFF0000}]
    requirePixels(Source, 215, 60, Expected)
}

// Each dash takes the cap of its line, down to dashes without a length.
#test
{
    const Source = """
        <svg xmlns='http://www.w3.org/2000/svg' width='100' height='40' fill='none' stroke='red' stroke-width='8'>\
        <path d='M10 8H90' stroke-dasharray='12 16' stroke-linecap='round'/><path d='M10 20H90' stroke-dasharray='0 16' stroke-linecap='round'/>\
        <path d='M10 32H90' stroke-dasharray='12 16' stroke-linecap='square'/></svg>
        """

    const Expected: [?] ExpectedPixel = [
        {8,  8,  0xFFFF0000},
        {24, 8,  0xFFFF0000},
        {30, 8,  0x00000000},
        {36, 8,  0xFFFF0000},
        {6,  4,  0x00000000},
        {10, 20, 0xFFFF0000},
        {18, 20, 0x00000000},
        {26, 20, 0xFFFF0000},
        {24, 32, 0xFFFF0000},
        {30, 32, 0x00000000},
        {36, 32, 0xFFFF0000},
        {7,  29, 0xFFFF0000}]
    requirePixels(Source, 100, 40, Expected)
}
