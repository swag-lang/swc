#global #[Swag.StrictSafety]
#global private

using Core

internal const SvgFocalRadiusProbe = """
    <svg xmlns='http://www.w3.org/2000/svg' width='150' height='50'>\
    <defs>\
    <radialGradient id='inside' gradientUnits='userSpaceOnUse' cx='25' cy='25' r='20' fx='20' fr='8'>\
    <stop stop-color='white'/><stop offset='1' stop-color='black'/>\
    </radialGradient>\
    <radialGradient id='crossing' href='#inside' fx='42' spreadMethod='reflect'/>\
    <radialGradient id='around' href='#inside' fx='10' fr='40' spreadMethod='repeat'/>\
    </defs>\
    <rect width='50' height='50' fill='url(#inside)'/>\
    <rect width='50' height='50' fill='url(#crossing)' transform='translate(50)'/>\
    <rect width='50' height='50' fill='url(#around)' transform='translate(100)'/>\
    </svg>
    """

// A focal circle inside the outer one fills the plane.
#test
{
    const Source = """
        <svg xmlns='http://www.w3.org/2000/svg' width='150' height='50'>\
        <radialGradient id='a' gradientUnits='userSpaceOnUse' cx='25' cy='25' r='20' fx='20' fy='25' fr='8' spreadMethod='pad'><stop stop-color='red'/><stop offset='.5' stop-color='lime'/><stop offset='1' stop-color='blue' stop-opacity='.5'/></radialGradient>\
        <rect width='50' height='50' fill='url(#a)' transform='translate(0)'/>\
        <radialGradient id='b' gradientUnits='userSpaceOnUse' cx='25' cy='25' r='20' fx='20' fy='25' fr='8' spreadMethod='reflect'><stop stop-color='red'/><stop offset='.5' stop-color='lime'/><stop offset='1' stop-color='blue' stop-opacity='.5'/></radialGradient>\
        <rect width='50' height='50' fill='url(#b)' transform='translate(50)'/>\
        <radialGradient id='c' gradientUnits='userSpaceOnUse' cx='25' cy='25' r='20' fx='20' fy='25' fr='8' spreadMethod='repeat'><stop stop-color='red'/><stop offset='.5' stop-color='lime'/><stop offset='1' stop-color='blue' stop-opacity='.5'/></radialGradient>\
        <rect width='50' height='50' fill='url(#c)' transform='translate(100)'/>\
        </svg>
        """

    const Expected: [?] ExpectedPixel = [
        {6,   25, 0xB6006D93},
        {16,  30, 0xFFFF0000},
        {33,  18, 0xFF27D900},
        {46,  40, 0x800000FD},
        {56,  25, 0xB6006D92},
        {66,  30, 0xFFAF4F00},
        {83,  18, 0xFF27D900},
        {96,  40, 0xE700D02F},
        {106, 25, 0xB6006D93},
        {116, 30, 0xA7004FB0},
        {133, 18, 0xFF27D900},
        {146, 40, 0xFF2FCF00}]
    requirePixels(Source, 150, 50, Expected)
}

// Circles that cross leave the part outside their cone empty.
#test
{
    const Source = """
        <svg xmlns='http://www.w3.org/2000/svg' width='150' height='50'>\
        <radialGradient id='a' gradientUnits='userSpaceOnUse' cx='25' cy='25' r='20' fx='42' fy='25' fr='8' spreadMethod='pad'><stop stop-color='red'/><stop offset='.5' stop-color='lime'/><stop offset='1' stop-color='blue' stop-opacity='.5'/></radialGradient>\
        <rect width='50' height='50' fill='url(#a)' transform='translate(0)'/>\
        <radialGradient id='b' gradientUnits='userSpaceOnUse' cx='25' cy='25' r='20' fx='42' fy='25' fr='8' spreadMethod='reflect'><stop stop-color='red'/><stop offset='.5' stop-color='lime'/><stop offset='1' stop-color='blue' stop-opacity='.5'/></radialGradient>\
        <rect width='50' height='50' fill='url(#b)' transform='translate(50)'/>\
        <radialGradient id='c' gradientUnits='userSpaceOnUse' cx='25' cy='25' r='20' fx='42' fy='25' fr='8' spreadMethod='repeat'><stop stop-color='red'/><stop offset='.5' stop-color='lime'/><stop offset='1' stop-color='blue' stop-opacity='.5'/></radialGradient>\
        <rect width='50' height='50' fill='url(#c)' transform='translate(100)'/>\
        </svg>
        """

    const Expected: [?] ExpectedPixel = [
        {6,   25, 0x800000FF},
        {16,  30, 0x800000FD},
        {33,  18, 0x800000FF},
        {46,  40, 0x00000000},
        {56,  25, 0xCC009A66},
        {66,  30, 0xD500AA54},
        {83,  18, 0xB5006B95},
        {96,  40, 0x00000000},
        {106, 25, 0xCC009A66},
        {116, 30, 0xD500AA54},
        {133, 18, 0xFF956B00},
        {146, 40, 0x00000000}]
    requirePixels(Source, 150, 50, Expected)
}

// Circles that touch inside follow a parabola.
#test
{
    const Source = """
        <svg xmlns='http://www.w3.org/2000/svg' width='150' height='50'>\
        <radialGradient id='a' gradientUnits='userSpaceOnUse' cx='25' cy='25' r='20' fx='43' fy='25' fr='2' spreadMethod='pad'><stop stop-color='red'/><stop offset='.5' stop-color='lime'/><stop offset='1' stop-color='blue' stop-opacity='.5'/></radialGradient>\
        <rect width='50' height='50' fill='url(#a)' transform='translate(0)'/>\
        <radialGradient id='b' gradientUnits='userSpaceOnUse' cx='25' cy='25' r='20' fx='43' fy='25' fr='2' spreadMethod='reflect'><stop stop-color='red'/><stop offset='.5' stop-color='lime'/><stop offset='1' stop-color='blue' stop-opacity='.5'/></radialGradient>\
        <rect width='50' height='50' fill='url(#b)' transform='translate(50)'/>\
        <radialGradient id='c' gradientUnits='userSpaceOnUse' cx='25' cy='25' r='20' fx='43' fy='25' fr='2' spreadMethod='repeat'><stop stop-color='red'/><stop offset='.5' stop-color='lime'/><stop offset='1' stop-color='blue' stop-opacity='.5'/></radialGradient>\
        <rect width='50' height='50' fill='url(#c)' transform='translate(100)'/>\
        </svg>
        """

    const Expected: [?] ExpectedPixel = [
        {6,   25, 0x8A0016EB},
        {16,  30, 0xC900936B},
        {33,  18, 0xFF619F00},
        {46,  40, 0x00000000},
        {56,  25, 0x8A0014EB},
        {66,  30, 0xC900936B},
        {83,  18, 0xFF619F00},
        {96,  40, 0x00000000},
        {106, 25, 0x8A0016EB},
        {116, 30, 0xC900936B},
        {133, 18, 0xFF619F00},
        {146, 40, 0x00000000}]
    requirePixels(Source, 150, 50, Expected)
}

// Circles of one size paint a band.
#test
{
    const Source = """
        <svg xmlns='http://www.w3.org/2000/svg' width='150' height='50'>\
        <radialGradient id='a' gradientUnits='userSpaceOnUse' cx='25' cy='25' r='20' fx='25' fy='45' fr='20' spreadMethod='pad'><stop stop-color='red'/><stop offset='.5' stop-color='lime'/><stop offset='1' stop-color='blue' stop-opacity='.5'/></radialGradient>\
        <rect width='50' height='50' fill='url(#a)' transform='translate(0)'/>\
        <radialGradient id='b' gradientUnits='userSpaceOnUse' cx='25' cy='25' r='20' fx='25' fy='45' fr='20' spreadMethod='reflect'><stop stop-color='red'/><stop offset='.5' stop-color='lime'/><stop offset='1' stop-color='blue' stop-opacity='.5'/></radialGradient>\
        <rect width='50' height='50' fill='url(#b)' transform='translate(50)'/>\
        <radialGradient id='c' gradientUnits='userSpaceOnUse' cx='25' cy='25' r='20' fx='25' fy='45' fr='20' spreadMethod='repeat'><stop stop-color='red'/><stop offset='.5' stop-color='lime'/><stop offset='1' stop-color='blue' stop-opacity='.5'/></radialGradient>\
        <rect width='50' height='50' fill='url(#c)' transform='translate(100)'/>\
        </svg>
        """

    const Expected: [?] ExpectedPixel = [
        {6,   25, 0x800000FF},
        {16,  30, 0x800000FD},
        {33,  18, 0x800000FF},
        {46,  40, 0x00000000},
        {56,  25, 0xDA00B54A},
        {66,  30, 0xFF42BC00},
        {83,  18, 0xFF8A7600},
        {96,  40, 0x00000000},
        {106, 25, 0xFF4AB500},
        {116, 30, 0xDE00BC41},
        {133, 18, 0xFF8A7600},
        {146, 40, 0x00000000}]
    requirePixels(Source, 150, 50, Expected)
}

// A focal circle around the outer one reverses the cone.
#test
{
    const Source = """
        <svg xmlns='http://www.w3.org/2000/svg' width='150' height='50'>\
        <radialGradient id='a' gradientUnits='userSpaceOnUse' cx='25' cy='25' r='20' fx='10' fy='25' fr='40' spreadMethod='pad'><stop stop-color='red'/><stop offset='.5' stop-color='lime'/><stop offset='1' stop-color='blue' stop-opacity='.5'/></radialGradient>\
        <rect width='50' height='50' fill='url(#a)' transform='translate(0)'/>\
        <radialGradient id='b' gradientUnits='userSpaceOnUse' cx='25' cy='25' r='20' fx='10' fy='25' fr='40' spreadMethod='reflect'><stop stop-color='red'/><stop offset='.5' stop-color='lime'/><stop offset='1' stop-color='blue' stop-opacity='.5'/></radialGradient>\
        <rect width='50' height='50' fill='url(#b)' transform='translate(50)'/>\
        <radialGradient id='c' gradientUnits='userSpaceOnUse' cx='25' cy='25' r='20' fx='10' fy='25' fr='40' spreadMethod='repeat'><stop stop-color='red'/><stop offset='.5' stop-color='lime'/><stop offset='1' stop-color='blue' stop-opacity='.5'/></radialGradient>\
        <rect width='50' height='50' fill='url(#c)' transform='translate(100)'/>\
        </svg>
        """

    const Expected: [?] ExpectedPixel = [
        {6,   25, 0x800000FF},
        {16,  30, 0x800000FD},
        {33,  18, 0x800000FF},
        {46,  40, 0xFFE21C00},
        {56,  25, 0x8A0016EB},
        {66,  30, 0xCB009767},
        {83,  18, 0xFF55AA00},
        {96,  40, 0xFFE21C00},
        {106, 25, 0xFFE91600},
        {116, 30, 0xFF679700},
        {133, 18, 0xD500AA55},
        {146, 40, 0xFFE21C00}]
    requirePixels(Source, 150, 50, Expected)
}

// A larger focal circle beside the outer one narrows the cone.
#test
{
    const Source = """
        <svg xmlns='http://www.w3.org/2000/svg' width='150' height='50'>\
        <radialGradient id='a' gradientUnits='userSpaceOnUse' cx='25' cy='25' r='20' fx='90' fy='25' fr='30' spreadMethod='pad'><stop stop-color='red'/><stop offset='.5' stop-color='lime'/><stop offset='1' stop-color='blue' stop-opacity='.5'/></radialGradient>\
        <rect width='50' height='50' fill='url(#a)' transform='translate(0)'/>\
        <radialGradient id='b' gradientUnits='userSpaceOnUse' cx='25' cy='25' r='20' fx='90' fy='25' fr='30' spreadMethod='reflect'><stop stop-color='red'/><stop offset='.5' stop-color='lime'/><stop offset='1' stop-color='blue' stop-opacity='.5'/></radialGradient>\
        <rect width='50' height='50' fill='url(#b)' transform='translate(50)'/>\
        <radialGradient id='c' gradientUnits='userSpaceOnUse' cx='25' cy='25' r='20' fx='90' fy='25' fr='30' spreadMethod='repeat'><stop stop-color='red'/><stop offset='.5' stop-color='lime'/><stop offset='1' stop-color='blue' stop-opacity='.5'/></radialGradient>\
        <rect width='50' height='50' fill='url(#c)' transform='translate(100)'/>\
        </svg>
        """

    const Expected: [?] ExpectedPixel = [
        {6,   25, 0x800000FF},
        {16,  30, 0x800000FD},
        {33,  18, 0x800000FF},
        {46,  40, 0x9C0038C6},
        {56,  25, 0xFF07F800},
        {66,  30, 0xDD00BB43},
        {83,  18, 0xA30046B9},
        {96,  40, 0x9C0038C6},
        {106, 25, 0xFC00F807},
        {116, 30, 0xFF43BB00},
        {133, 18, 0xFFB94700},
        {146, 40, 0x9C0038C6}]
    requirePixels(Source, 150, 50, Expected)
}

// Concentric circles can shrink towards the outer radius.
#test
{
    const Source = """
        <svg xmlns='http://www.w3.org/2000/svg' width='150' height='50'>\
        <radialGradient id='a' gradientUnits='userSpaceOnUse' cx='25' cy='25' r='20' fx='25' fy='25' fr='40' spreadMethod='pad'><stop stop-color='red'/><stop offset='.5' stop-color='lime'/><stop offset='1' stop-color='blue' stop-opacity='.5'/></radialGradient>\
        <rect width='50' height='50' fill='url(#a)' transform='translate(0)'/>\
        <radialGradient id='b' gradientUnits='userSpaceOnUse' cx='25' cy='25' r='20' fx='25' fy='25' fr='40' spreadMethod='reflect'><stop stop-color='red'/><stop offset='.5' stop-color='lime'/><stop offset='1' stop-color='blue' stop-opacity='.5'/></radialGradient>\
        <rect width='50' height='50' fill='url(#b)' transform='translate(50)'/>\
        <radialGradient id='c' gradientUnits='userSpaceOnUse' cx='25' cy='25' r='20' fx='25' fy='25' fr='40' spreadMethod='repeat'><stop stop-color='red'/><stop offset='.5' stop-color='lime'/><stop offset='1' stop-color='blue' stop-opacity='.5'/></radialGradient>\
        <rect width='50' height='50' fill='url(#c)' transform='translate(100)'/>\
        </svg>
        """

    const Expected: [?] ExpectedPixel = [
        {6,   25, 0x800000FF},
        {16,  30, 0x800000FD},
        {33,  18, 0x800000FF},
        {46,  40, 0xD200A659},
        {56,  25, 0x930026D9},
        {66,  30, 0xFD00FC03},
        {83,  18, 0xF600ED13},
        {96,  40, 0xD200A559},
        {106, 25, 0xFFD92600},
        {116, 30, 0xFF03FB00},
        {133, 18, 0xFF12EE00},
        {146, 40, 0xD200A659}]
    requirePixels(Source, 150, 50, Expected)
}
