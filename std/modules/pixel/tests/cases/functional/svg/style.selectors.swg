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

// Every attribute condition of the language, on values with blanks and references.
// A line feed written as a reference is not a blank.
#test
{
    const Source = """
        <svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" id="root" lang="fr-CA" width="200" height="10"><style>
          [data-a]{fill:red} [data-b=x]{fill:lime} [data-c="x y"]{fill:blue} [data-d~=y]{fill:aqua}
          [data-e|=en]{fill:magenta} [data-f^=ab]{fill:orange} [data-g$="yz"]{fill:olive} [data-h*='mm']{fill:teal}
          [data-i="AB" i]{fill:navy} [data-j="AB"]{fill:red} [data-k^=""]{fill:red}
          rect[fill=red][data-l]{fill:green} [data-m="a&amp;b"]{fill:purple}
        </style>
          <rect x="0" width="10" height="10" data-a="1"/>
          <rect x="10" width="10" height="10" data-a=""/>
          <rect x="20" width="10" height="10" data-b="x"/>
          <rect x="30" width="10" height="10" data-b="xx"/>
          <rect x="40" width="10" height="10" data-c="x y"/>
          <rect x="50" width="10" height="10" data-d="x y z"/>
          <rect x="60" width="10" height="10" data-d="xy"/>
          <rect x="70" width="10" height="10" data-e="en-US"/>
          <rect x="80" width="10" height="10" data-e="en"/>
          <rect x="90" width="10" height="10" data-e="eng"/>
          <rect x="100" width="10" height="10" data-f="abc"/>
          <rect x="110" width="10" height="10" data-f="cab"/>
          <rect x="120" width="10" height="10" data-g="xyz"/>
          <rect x="130" width="10" height="10" data-h="ammo"/>
          <rect x="140" width="10" height="10" data-i="ab"/>
          <rect x="150" width="10" height="10" data-j="ab"/>
          <rect x="160" width="10" height="10" data-k="ab"/>
          <rect x="170" width="10" height="10" fill="red" data-l="1"/>
          <rect x="180" width="10" height="10" data-m="a&amp;b"/>
          <rect x="190" width="10" height="10" data-c='x&#10;y'/>
        </svg>
        """
    requireRow(Source, [Argb.Red, Argb.Red, Argb.Lime, Argb.Black, Argb.Blue, Argb.Cyan, Argb.Black, Argb.Magenta, Argb.Magenta, Argb.Black, Argb.Orange, Argb.Black, Argb.Olive, Argb.Teal, Argb.Navy, Argb.Black, Argb.Black, Argb.Green, Argb.Purple, Argb.Black])
}

// Sibling combinators skip comments, and combine with ancestors and with the place of an element.
#test
{
    const Source = """
        <svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" id="root" lang="fr-CA" width="170" height="10"><style>
          .a + rect{fill:red} .b ~ rect{fill:lime} .c + .d + rect{fill:blue} g ~ rect.e{fill:magenta}
          rect:first-child{stroke:none} g rect:last-child{fill:orange} g > :only-child{fill:teal}
          g + rect{fill:olive} .a+.f~.z{fill:pink}
        </style>
          <rect x="0" width="10" height="10" class="a"/>
          <rect x="10" width="10" height="10" />
          <rect x="20" width="10" height="10" class="f"/>
          <rect x="30" width="10" height="10" class="z"/>
          <g><rect x="40" width="10" height="10"/></g>
          <rect x="50" width="10" height="10" class="g"/>
          <rect x="60" width="10" height="10" />
          <g><rect x="70" width="10" height="10" /><path/></g>
          <g><path/>
          <rect x="80" width="10" height="10" /></g>
          <rect x="90" width="10" height="10" />
          <rect x="100" width="10" height="10" class="b"/>
          <rect x="110" width="10" height="10" />
          <!-- c --><rect x="120" width="10" height="10" />
          <rect x="130" width="10" height="10" class="c"/>
          <rect x="140" width="10" height="10" class="d"/>
          <rect x="150" width="10" height="10" />
          <rect x="160" width="10" height="10" class="e"/>
        </svg>
        """
    requireRow(Source, [Argb.Black, Argb.Red, Argb.Black, Argb.Black, Argb.Orange, Argb.Olive, Argb.Black, Argb.Black, Argb.Orange, Argb.Olive, Argb.Black, Argb.Lime, Argb.Lime, Argb.Lime, Argb.Lime, Argb.Blue, Argb.Magenta])
}

// The root, the place among siblings, and lists that an unknown or damaged condition makes invalid. A pseudo-class
// that needs a pointer matches nothing.
#test
{
    const Source = """
        <svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" id="root" lang="fr-CA" width="100" height="10"><style>
          :root{fill:lime} :first-child rect.a{fill:red} rect:root{fill:red} g:first-child{fill:blue}
          rect:hover, .b{fill:orange} rect:nonsense, .c{fill:orange} .d::before, .e{fill:teal} .f:not(.x){}
          rect[, .g{fill:red} .h, > rect{fill:red} .i &gt; rect{fill:aqua} :root > .j{fill:magenta}
        </style>
          <rect x="0" width="10" height="10" class="a"/>
          <rect x="10" width="10" height="10" />
          <g><rect x="20" width="10" height="10" /></g>
          <rect x="30" width="10" height="10" class="b"/>
          <rect x="40" width="10" height="10" class="c"/>
          <rect x="50" width="10" height="10" class="e"/>
          <rect x="60" width="10" height="10" class="g"/>
          <rect x="70" width="10" height="10" class="h"/>
          <g class="i"><rect x="80" width="10" height="10" /></g>
          <rect x="90" width="10" height="10" class="j"/>
        </svg>
        """
    requireRow(Source, [Argb.Red, Argb.Lime, Argb.Lime, Argb.Orange, Argb.Lime, Argb.Teal, Argb.Lime, Argb.Lime, Argb.Lime, Argb.Lime])
}

// An important declaration wins over the `style` attribute, unless that one is important too.
#test
{
    const Source = """
        <svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" id="root" lang="fr-CA" width="100" height="10"><style>
          .a{fill:red!important} #b{fill:lime} .b{fill:blue !important} .c{fill:red ! IMPORTANT;fill:blue}
          .d{fill:red!important} rect.d{fill:lime!important} .e{fill:red!important} .f{fill:red !importantx}
          .g{fill:red!}
        </style>
          <rect x="0" width="10" height="10" class="a" style="fill:lime"/>
          <rect x="10" width="10" height="10" id="b" class="b"/>
          <rect x="20" width="10" height="10" class="c"/>
          <rect x="30" width="10" height="10" class="d"/>
          <rect x="40" width="10" height="10" class="e" style="fill:lime!important"/>
          <rect x="50" width="10" height="10" style="fill:lime!important;fill:red"/>
          <rect x="60" width="10" height="10" class="f" fill="blue"/>
          <rect x="70" width="10" height="10" class="g" fill="blue"/>
          <rect x="80" width="10" height="10" fill="blue!important"/>
          <rect x="90" width="10" height="10" class="a" fill="blue"/>
        </svg>
        """
    requireRow(Source, [Argb.Red, Argb.Blue, Argb.Red, Argb.Lime, Argb.Lime, Argb.Lime, Argb.Blue, Argb.Blue, Argb.Black, Argb.Red])
}

// Media queries see a light screen of the size of the picture. An unknown feature matches neither way.
#test
{
    const Source = """
        <svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" id="root" lang="fr-CA" width="250" height="10"><style>
          rect{fill:blue} @media print{.x0{fill:red}.y{fill:lime}} @media screen{.x1{fill:red}.y{fill:lime}}
          @media not print{.x2{fill:red}.y{fill:lime}} @media not screen{.x3{fill:red}.y{fill:lime}}
          @media all and (prefers-color-scheme: dark){.x4{fill:red}.y{fill:lime}}
          @media (prefers-color-scheme: light){.x5{fill:red}.y{fill:lime}}
          @media only screen and (min-width: 1px){.x6{fill:red}.y{fill:lime}}
          @media (max-width: 10px){.x7{fill:red}.y{fill:lime}}
          @media (min-width:100px), print{.x8{fill:red}.y{fill:lime}}
          @media (width &gt;= 100px){.x9{fill:red}.y{fill:lime}}
          @media (100px &lt;= width &lt; 9000px){.x10{fill:red}.y{fill:lime}}
          @media (foo: bar){.x11{fill:red}.y{fill:lime}} @media not (foo:bar){.x12{fill:red}.y{fill:lime}}
          @media not all and (max-width:10px){.x13{fill:red}.y{fill:lime}}
          @media (min-width:1px) and (max-width:9999px){.x14{fill:red}.y{fill:lime}}
          @media (max-width:1px) or (min-width:2px){.x15{fill:red}.y{fill:lime}}
          @media ((max-width:1px) or (min-width:2px)) and (not (width:3px)){.x16{fill:red}.y{fill:lime}}
          @media (orientation: portrait){.x17{fill:red}.y{fill:lime}}
          @media (orientation:landscape){.x18{fill:red}.y{fill:lime}} @media {.x19{fill:red}.y{fill:lime}}
          @media (min-width:1px) and (max-width:2px) or (width){.x20{fill:red}.y{fill:lime}}
          @media tv{.x21{fill:red}.y{fill:lime}} @media (width){.x22{fill:red}.y{fill:lime}}
          @media (height &lt; 5px){.x23{fill:red}.y{fill:lime}}
        </style>
          <rect x="0" width="10" height="10" class="x0"/>
          <rect x="10" width="10" height="10" class="x1"/>
          <rect x="20" width="10" height="10" class="x2"/>
          <rect x="30" width="10" height="10" class="x3"/>
          <rect x="40" width="10" height="10" class="x4"/>
          <rect x="50" width="10" height="10" class="x5"/>
          <rect x="60" width="10" height="10" class="x6"/>
          <rect x="70" width="10" height="10" class="x7"/>
          <rect x="80" width="10" height="10" class="x8"/>
          <rect x="90" width="10" height="10" class="x9"/>
          <rect x="100" width="10" height="10" class="x10"/>
          <rect x="110" width="10" height="10" class="x11"/>
          <rect x="120" width="10" height="10" class="x12"/>
          <rect x="130" width="10" height="10" class="x13"/>
          <rect x="140" width="10" height="10" class="x14"/>
          <rect x="150" width="10" height="10" class="x15"/>
          <rect x="160" width="10" height="10" class="x16"/>
          <rect x="170" width="10" height="10" class="x17"/>
          <rect x="180" width="10" height="10" class="x18"/>
          <rect x="190" width="10" height="10" class="x19"/>
          <rect x="200" width="10" height="10" class="x20"/>
          <rect x="210" width="10" height="10" class="x21"/>
          <rect x="220" width="10" height="10" class="x22"/>
          <rect x="230" width="10" height="10" class="x23"/>
          <rect x="240" width="10" height="10" class="y"/>
        </svg>
        """
    requireRow(Source, [Argb.Blue, Argb.Red, Argb.Red, Argb.Blue, Argb.Blue, Argb.Red, Argb.Red, Argb.Blue, Argb.Red, Argb.Red, Argb.Red, Argb.Blue, Argb.Blue, Argb.Red, Argb.Red, Argb.Red, Argb.Red, Argb.Blue, Argb.Red, Argb.Red, Argb.Blue, Argb.Blue, Argb.Red, Argb.Blue, Argb.Lime])
}

// Comments, strings, nested and unclosed blocks end where they do in a browser.
#test
{
    const Source = """
        <svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" id="root" lang="fr-CA" width="110" height="10"><style>
          /* } .a{fill:red} */ .a{fill:lime} @import url("x.css"); .b{fill:red} @font-face{font-family:x;src:url(a)}
          .c{fill:orange} @media screen{ @media print{.d{fill:red}} .d{fill:teal} } .e{fill:olive}
          @keyframes k{from{fill:red}to{fill:blue}} .f{fill:navy} .g[data-x="}"]{fill:red} .h{fill:aqua;} }
          .i{fill:red} .j{fill:lime} .k{fill:magenta
        </style>
          <rect x="0" width="10" height="10" class="a"/>
          <rect x="10" width="10" height="10" class="b"/>
          <rect x="20" width="10" height="10" class="c"/>
          <rect x="30" width="10" height="10" class="d"/>
          <rect x="40" width="10" height="10" class="e"/>
          <rect x="50" width="10" height="10" class="f"/>
          <rect x="60" width="10" height="10" class="g" data-x="}"/>
          <rect x="70" width="10" height="10" class="h"/>
          <rect x="80" width="10" height="10" class="i"/>
          <rect x="90" width="10" height="10" class="j"/>
          <rect x="100" width="10" height="10" class="k"/>
        </svg>
        """
    requireRow(Source, [Argb.Lime, Argb.Red, Argb.Orange, Argb.Teal, Argb.Olive, Argb.Navy, Argb.Red, Argb.Cyan, Argb.Black, Argb.Lime, Argb.Magenta])
}

// Gradient stops take their color and opacity from the same cascade.
#test
{
    const Source = """
        <svg xmlns="http://www.w3.org/2000/svg" width="200" height="60"><style>
          .p { stop-color: #f00 } .q { stop-color: #00f; stop-opacity: .5 } #r { stop-color: lime !important }
          stop + stop.s { stop-color: orange } linearGradient stop:last-child.t { stop-color: teal }
        </style>
        <linearGradient id="a"><stop class="p"/><stop offset="1" class="q"/></linearGradient>
        <linearGradient id="b">
          <stop id="r" style="stop-color:red"/><stop offset=".5" class="s"/><stop offset="1" class="t"/>
        </linearGradient>
        <rect width="200" height="30" fill="url(#a)"/><rect y="30" width="200" height="30" fill="url(#b)"/></svg>
        """
    let drawing = expect Svg.Drawing.parse(Source)
    let image   = drawing.rasterize(200, 60)
    const Marks: [?] {x, y: s32, color: u32, alpha: s32} = [{1, 15, 0xFE0001, 254}, {198, 15, 0x0100FE, 128}, {1, 45, 0x04FE00, 255}, {100, 45, 0xFFA500, 255}, {198, 45, 0x018080, 255}]
    for mark in Marks
    {
        let color = image.pixelColor(mark.x, mark.y)
        Swag.require(Math.abs(color.r - cast(s32, mark.color >> 16 & 0xFF)) <= 6 and
                     Math.abs(color.g - cast(s32, mark.color >> 8 & 0xFF)) <= 6 and
                     Math.abs(color.b - cast(s32, mark.color & 0xFF)) <= 6 and
                     Math.abs(color.a - mark.alpha) <= 3,
                     Format.toString("% %: %", mark.x, mark.y, color).toString())
    }
}

// Selectors over many siblings stop after a bounded amount of work.
#test
{
    var source: String = "<svg xmlns='http://www.w3.org/2000/svg' width='10' height='10'><style>.a ~ .b ~ rect { fill: red }</style>"
    for 40_000
    {
        source.append("<rect class='b' width='1' height='1'/>")
    }

    source.append("</svg>")
    let drawing = expect Svg.Drawing.parse(source.toString())
    Swag.require(drawing.rasterize(10, 10, 1).pixelColor(0, 0) == Color.fromArgb(Argb.Black))
}
