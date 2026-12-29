#global #[Swag.StrictSafety]
#global private

using Core

internal const SvgMaskProbe = """
    <svg xmlns='http://www.w3.org/2000/svg' width='120' height='40'>\
    <defs><linearGradient id='g'><stop stop-color='white'/><stop offset='1' stop-color='black'/></linearGradient>\
    <mask id='m'><rect width='120' height='40' fill='url(#g)'/></mask></defs>\
    <g mask='url(#m)'><rect width='70' height='40' fill='red'/><circle cx='70' cy='20' r='18' fill='blue'/></g>\
    </svg>
    """

// The luminance and the alpha of a gradient hide a shape, and white shows it.
#test
{
    const Source = """
        <svg xmlns='http://www.w3.org/2000/svg' width='120' height='40'>\
        <defs><linearGradient id='g'><stop stop-color='white'/><stop offset='1' stop-color='black'/></linearGradient>\
        <mask id='m'><rect width='120' height='40' fill='url(#g)'/></mask></defs>\
        <rect width='120' height='40' fill='blue' mask='url(#m)'/>\
        </svg>
        """

    const Expected: [?] ExpectedPixel = [
        {10,  20, 0xE80000FF},
        {60,  20, 0x7E0000FF},
        {110, 20, 0x140000FF}]
    requirePixels(Source, 120, 40, Expected)
}

// A mask covers its group once, and black hides what white shows below it.
#test
{
    const Source = """
        <svg xmlns='http://www.w3.org/2000/svg' width='80' height='60'>\
        <mask id='m' fill='white'><circle cx='40' cy='30' r='25'/><circle cx='40' cy='30' r='8' fill='black'/></mask>\
        <g mask='url(#m)' opacity='.5'><rect width='45' height='60' fill='red'/><rect x='35' width='45' height='60' fill='green'/></g>\
        </svg>
        """

    const Expected: [?] ExpectedPixel = [
        {20, 30, 0x80FF0000},
        {30, 30, 0x80FF0000},
        {40, 30, 0x00000000},
        {47, 20, 0x80008000},
        {55, 30, 0x80008000},
        {70, 30, 0x00000000}]
    requirePixels(Source, 80, 60, Expected)
}

// An alpha mask ignores the colors of its content.
#test
{
    const Source = """
        <svg xmlns='http://www.w3.org/2000/svg' width='40' height='40'>\
        <mask id='m' mask-type='alpha'><circle cx='20' cy='20' r='15' fill='black' fill-opacity='.6'/></mask>\
        <rect width='40' height='40' fill='red' mask='url(#m)'/>\
        </svg>
        """

    const Expected: [?] ExpectedPixel = [
        {20, 20, 0x99FF0000},
        {8,  20, 0x99FF0000},
        {2,  2,  0x00000000}]
    requirePixels(Source, 40, 40, Expected)
}

// Box units follow the transform of each element that uses the mask, and the region limits it.
#test
{
    const Source = """
        <svg xmlns='http://www.w3.org/2000/svg' width='120' height='60'>\
        <defs><mask id='m' maskContentUnits='objectBoundingBox'><circle cx='.5' cy='.5' r='.45' fill='#ff0'/></mask>\
        <mask id='r' maskUnits='userSpaceOnUse' x='50' y='50' width='20' height='8'><rect width='200' height='200' fill='red'/></mask></defs>\
        <rect width='40' height='40' fill='purple' mask='url(#m)'/>\
        <g transform='translate(80 30) rotate(30)'><rect x='-20' y='-10' width='40' height='20' fill='purple' stroke='black' stroke-width='6' mask='url(#m)'/></g>\
        <rect x='30' y='46' width='60' height='14' mask='url(#r)'/>\
        </svg>
        """

    const Expected: [?] ExpectedPixel = [
        {20,  20, 0xED800080},
        {4,   4,  0x00000000},
        {38,  38, 0x00000000},
        {80,  30, 0xED800080},
        {65,  14, 0x00000000},
        {103, 30, 0x00000000},
        {60,  55, 0x36000000}]
    requirePixels(Source, 120, 60, Expected)
}

// Masks nest, a clip applies too, and a picture that a mask holds is not painted by itself.
#test
{
    const Source = """
        <svg xmlns='http://www.w3.org/2000/svg' width='100' height='100'>\
        <mask id='outer'><rect width='100' height='40' fill='white' mask='url(#inner)'/></mask>\
        <mask id='inner'><rect x='10' width='40' height='40' fill='#fff'/><rect x='30' width='60' height='40' fill='#888'/></mask>\
        <rect width='100' height='40' fill='teal' mask='url(#outer)'/>\
        <clipPath id='k'><circle cx='50' cy='70' r='28'/></clipPath>\
        <mask id='half'><rect width='100' height='100' fill='white' fill-opacity='.5'/></mask>\
        <g clip-path='url(#k)' mask='url(#half)'><rect y='40' width='50' height='60'/><rect x='50' y='40' width='50' height='60' fill='lime'/></g>\
        </svg>
        """

    const Expected: [?] ExpectedPixel = [
        {20, 20, 0xFF008080},
        {35, 20, 0x88008080},
        {70, 20, 0x88008080},
        {30, 60, 0x80000000},
        {60, 60, 0x8000FF00},
        {90, 60, 0x00000000},
        {5,  95, 0x00000000}]
    requirePixels(Source, 100, 100, Expected)
}

// An empty mask hides its element, a missing one changes nothing, and a cycle ends.
#test
{
    const Source = """
        <svg xmlns='http://www.w3.org/2000/svg' width='80' height='20'>\
        <mask id='empty'/><rect width='20' height='20' mask='url(#empty)'/>\
        <rect x='20' width='20' height='20' fill='red' mask='url(#missing)'/>\
        <mask id='loop'><rect x='40' width='40' height='20' fill='white' mask='url(#loop)'/></mask><rect x='40' width='20' height='20' fill='blue' mask='url(#loop)'/>\
        </svg>
        """

    const Expected: [?] ExpectedPixel = [
        {10, 10, 0x00000000},
        {30, 10, 0xFFFF0000},
        {50, 10, 0xFF0000FF},
        {65, 10, 0x00000000}]
    requirePixels(Source, 80, 20, Expected)
}

// The four corner marks of the Adwaita display icon take half of the strength of the picture.
#test
{
    const Source = """
        <svg xmlns='http://www.w3.org/2000/svg' width='32' height='32'>\
        <filter id='f' height='100%' width='100%' x='0%' y='0%'><feColorMatrix in='SourceGraphic' type='matrix' values='0 0 0 0 1 0 0 0 0 1 0 0 0 0 1 0 0 0 1 0'/></filter>\
        <mask id='m'><g filter='url(#f)'><rect width='32' height='32' fill-opacity='.5'/></g></mask>\
        <rect width='32' height='32' fill='#246'/>\
        <g mask='url(#m)'><path d='M4 4h5v5H4zM23 4h5v5h-5zM4 23h5v5H4zM23 23h5v5h-5z' fill='white'/></g>\
        </svg>
        """

    const Expected: [?] ExpectedPixel = [
        {6,  6,  0xFF91A2B3},
        {25, 6,  0xFF91A2B3},
        {6,  25, 0xFF91A2B3},
        {25, 25, 0xFF91A2B3},
        {16, 16, 0xFF224466}]
    requirePixels(Source, 32, 32, Expected)
}
