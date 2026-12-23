#global private

using Swag, Core

// Fills one ten-unit cell per color, and requires the colors of the row in order.
func requireRow(source: string, colors: [..] const Argb)
{
    let drawing = expect Svg.Drawing.parse(source)
    let image   = drawing.rasterize(cast(s32, colors.count) * 10, 10, 1)
    for color, index in colors
    {
        let pixel = image.pixelColor(cast(s32, index) * 10 + 5, 5)
        Swag.require(pixel == Color.fromArgb(color), Format.toString("cell %: %", index, pixel).toString())
    }
}

// A selector tests the ancestors in order, at any distance or as direct children.
#test
{
    const Source = """
        <svg xmlns="http://www.w3.org/2000/svg" id="root" width="60" height="10"><style>
          #root .group rect { fill: #ff0000 }
          .outer > .group > .leaf { fill: #00ff00 }
          .group .outer rect { fill: #0000ff }
          rect.a.b { fill: #ff00ff }
        </style>
          <rect width="10" height="10"/>
          <g class="outer x"><g class="group">
            <g><rect x="10" width="10" height="10"/></g>
            <path class="leaf" d="M20 0h10v10h-10z"/>
            <g><path class="leaf" d="M30 0h10v10h-10z"/></g>
          </g></g>
          <rect class="b c a" x="40" width="10" height="10"/>
          <rect class="b c" x="50" width="10" height="10"/>
        </svg>
        """
    requireRow(Source, [Argb.Black, Argb.Red, Argb.Lime, Argb.Black, Argb.Magenta, Argb.Black])
}

// The search goes on above a parent that matches when its own parent does not.
#test
{
    const Source = """
        <svg xmlns="http://www.w3.org/2000/svg" width="20" height="10"><style>
          .a > .b rect { fill: red }
        </style>
          <g class="a"><g class="b"><g class="c"><g class="b"><rect width="10" height="10"/></g></g></g></g>
          <g class="c"><g class="b"><rect x="10" width="10" height="10"/></g></g>
        </svg>
        """
    requireRow(Source, [Argb.Red, Argb.Black])
}

// The alternatives of a list apply alone, and one that is not supported leaves the others.
#test
{
    const Source = """
        <svg xmlns="http://www.w3.org/2000/svg" width="50" height="10"><style>
          .none, .g rect,.solo , rect:hover, .odd[x="a,b"], #one /* note */ { fill: red }
          .g > , , .g path { fill: lime }
        </style>
          <g class="g"><rect width="10" height="10"/><path d="M10 0h10v10h-10z"/></g>
          <rect class="solo" x="20" width="10" height="10"/>
          <rect class="odd" x="30" width="10" height="10"/>
          <rect id="one" x="40" width="10" height="10"/>
        </svg>
        """
    requireRow(Source, [Argb.Red, Argb.Black, Argb.Red, Argb.Black, Argb.Red])
}

// Specificity wins over order, then order decides, and an inline declaration wins over both.
#test
{
    const Source = """
        <svg xmlns="http://www.w3.org/2000/svg" width="50" height="10"><style>
          #id { fill: red }
          .g .leaf.leaf { fill: lime }
          .g .leaf { fill: blue }
          g rect { fill: yellow }
          * { fill: cyan }
        </style>
          <g class="g">
            <rect id="id" class="leaf" width="10" height="10"/>
            <rect class="leaf" x="10" width="10" height="10"/>
            <rect x="20" width="10" height="10" fill="red"/>
            <rect class="leaf" x="30" width="10" height="10" style="fill:magenta"/>
            <path d="M40 0h10v10h-10z" fill="red"/>
          </g>
        </svg>
        """
    requireRow(Source, [Argb.Red, Argb.Lime, Argb.Yellow, Argb.Magenta, Argb.Cyan])
}

// A stylesheet also styles the elements before it and the root that contains it.
#test
{
    const Source = """
        <svg xmlns="http://www.w3.org/2000/svg" id="root" width="30" height="10">
          <!-- <style>rect { fill: blue }</style> -->
          <rect width="10" height="10"/>
          <rect class="late" x="10" width="10" height="10"/>
          <style title="a > b">#root { fill: red } .late { fill: lime }</style>
          <style/>
          <rect x="20" width="10" height="10"/>
        </svg>
        """
    requireRow(Source, [Argb.Red, Argb.Lime, Argb.Red])
}
