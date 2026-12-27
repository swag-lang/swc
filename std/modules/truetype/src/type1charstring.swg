#global #[Swag.StrictSafety, Swag.NeverLocks]

using Swag, Core

// Operators that follow the escape byte of a Type 1 charstring.
namespace Type1Escape
{
    const Seac            = 6_u8     // Standard encoding accented character.
    const Sbw             = 7_u8     // Sidebearing and width, on both axes.
    const Div             = 12_u8
    const CallOtherSubr   = 16_u8
    const Pop             = 17_u8
    const SetCurrentPoint = 33_u8
}

// Everything one run of a Type 1 charstring carries between its operators.
struct Type1State
{
    #[Swag.View]
    late font: *const Type1Font

    // What the operators draw, unless the width alone is asked.
    builder: OutlineBuilder
    draws:   bool

    stack: [MaxCharstringStack] f64
    depth: u32

    // Values the interpreter hands back to the charstring through `pop`, which is how the
    // format returns a result from the callable subroutines the language reserves.
    results:     [MaxCharstringStack] f64
    resultDepth: u32

    x:            f64
    y:            f64
    sideBearingX: f64
    width:        f64
    widthOnly:    bool
    finished:     bool

    // A flex is written as seven moves bracketed by two reserved subroutine calls; the
    // moves are collected here instead of being drawn, then replayed as two curves.
    flexing:   bool
    flexCount: u32
    flexX:     [8] f64
    flexY:     [8] f64

    composed: ComposedGlyph
    accentSideBearing: f64
}

private impl Type1State
{
    mtd push(value: f64) fail
    {
        if .depth >= MaxCharstringStack
        {
            try fault(.StackOverflow)
        }

        .stack[.depth] = value
        .depth         += 1
    }

    mtd pushResult(value: f64)
    {
        if .resultDepth < MaxCharstringStack
        {
            .results[.resultDepth] = value
            .resultDepth += 1
        }
    }

    mtd moveTo(x, y: f64)
    {
        .x = x
        .y = y

        if .flexing
        {
            if .flexCount < 8
            {
                .flexX[.flexCount] = x
                .flexY[.flexCount] = y
                .flexCount         += 1
            }

            return
        }

        if .draws
        {
            .builder.moveTo(x, y)
        }
    }

    mtd lineTo(x, y: f64)
    {
        .x = x
        .y = y
        if .draws
        {
            .builder.lineTo(x, y)
        }
    }

    mtd curveTo(c1x, c1y, c2x, c2y, x, y: f64)
    {
        .x = x
        .y = y
        if .draws
        {
            .builder.curveTo(c1x, c1y, c2x, c2y, x, y)
        }
    }

    // Draws a curve from the displacement each of its points adds to the previous one.
    mtd curveBy(dx1, dy1, dx2, dy2, dx3, dy3: f64)
    {
        let c1x = .x + dx1
        let c1y = .y + dy1
        let c2x = c1x + dx2
        let c2y = c1y + dy2
        .curveTo(c1x, c1y, c2x, c2y, c2x + dx3, c2y + dy3)
    }

    // Replays a collected flex as the two curves it stands for.
    //
    // The first collected move is a reference point the format uses to decide whether the
    // flex is shallow enough to draw as a straight line; the outline itself is the six
    // that follow.
    mtd emitFlex()
    {
        .flexing = false
        if .flexCount < 7 or not .draws
        {
            return
        }

        .builder.curveTo(.flexX[1], .flexY[1], .flexX[2], .flexY[2], .flexX[3], .flexY[3])
        .builder.curveTo(.flexX[4], .flexY[4], .flexX[5], .flexY[5], .flexX[6], .flexY[6])
        .x = .flexX[6]
        .y = .flexY[6]
    }
}

// Type 1 encodes wide operands as integers.
#[Swag.Inline]
private func readType1Number(code: [..] const u8, first: u8, pos: *u64)->s32 fail
{
    if first <= 246
    {
        return shortCffInteger(first, 0)
    }

    if first <= 254
    {
        let second = peekU8(code, deref pos)
        deref pos += 1
        return shortCffInteger(first, second)
    }

    let value = try readS32(code, deref pos)
    deref pos += 4
    return value
}

private func execType1(state: *Type1State, code: [..] const u8, depth: u32) fail
    where ends state.builder.work
{
    if depth >= MaxCharstringDepth
    {
        try fault(.NestedCalls)
    }

    using CharstringOp
    let stack: [..] const f64 = state.stack
    var pos = 0_u64
    while pos < code.count
    {
        let b0 = peekU8(code, pos)
        pos += 1

        if b0 >= 32
        {
            let operand = try readType1Number(code, b0, ref pos)
            try state.push(cast(f64, operand))
            continue
        }

        switch b0
        {
        case Hsbw:
            if state.depth >= 2
            {
                state.sideBearingX = stack[0]
                state.width        = stack[1]
                state.x            = stack[0]
                state.y            = 0
            }

            state.depth = 0
            if state.widthOnly
            {
                state.finished = true
                return
            }

        case ClosePath:
            if state.draws
            {
                state.builder.closeContour()
            }

            state.depth = 0

        case RMoveTo:
            if state.depth >= 2
            {
                state.moveTo(state.x + stack[0], state.y + stack[1])
            }

            state.depth = 0

        case HMoveTo:
            if state.depth >= 1
            {
                state.moveTo(state.x + stack[0], state.y)
            }

            state.depth = 0

        case VMoveTo:
            if state.depth >= 1
            {
                state.moveTo(state.x, state.y + stack[0])
            }

            state.depth = 0

        case RLineTo:
            if state.depth >= 2
            {
                state.lineTo(state.x + stack[0], state.y + stack[1])
            }

            state.depth = 0

        case HLineTo:
            if state.depth >= 1
            {
                state.lineTo(state.x + stack[0], state.y)
            }

            state.depth = 0

        case VLineTo:
            if state.depth >= 1
            {
                state.lineTo(state.x, state.y + stack[0])
            }

            state.depth = 0

        case RrCurveTo:
            if state.depth >= 6
            {
                state.curveBy(stack[0], stack[1], stack[2], stack[3], stack[4], stack[5])
            }

            state.depth = 0

        case VhCurveTo:
            if state.depth >= 4
            {
                state.curveBy(0, stack[0], stack[1], stack[2], stack[3], 0)
            }

            state.depth = 0

        case HvCurveTo:
            if state.depth >= 4
            {
                state.curveBy(stack[0], 0, stack[1], stack[2], 0, stack[3])
            }

            state.depth = 0

        case CallSubr:
            if not state.depth
            {
                break
            }

            state.depth -= 1
            let index = cast(s32, stack[state.depth])
            if index < 0 or cast(u64, index) >= state.font.subrs.count
            {
                try fault(.InvalidReference)
            }

            try execType1(state, state.font.codeOf(state.font.subrs[index]), depth + 1)
            if state.finished
            {
                return
            }

        case Return:
            return

        case EndChar:
            state.finished = true
            return

        case Escape:
            let b1 = peekU8(code, pos)
            pos += 1
            try execType1Escape(state, b1)
            if state.finished
            {
                return
            }

        default:
            state.depth = 0
        }

        if state.draws
        {
            try checkPointCount(ref state.builder.work)
        }
    }
}

private func execType1Escape(state: *Type1State, op: u8) fail
    where ends state.builder.work
{
    using Type1Escape
    switch op
    {
    case Sbw:
        if state.depth >= 4
        {
            state.sideBearingX = state.stack[0]
            state.width        = state.stack[2]
            state.x            = state.stack[0]
            state.y            = state.stack[1]
        }

        state.depth = 0
        if state.widthOnly
        {
            state.finished = true
        }

    case Seac:
        if state.depth >= 5
        {
            state.accentSideBearing = state.stack[0]
            state.composed = {adx: state.stack[1],
                              ady: state.stack[2],
                              base: cast(s32, state.stack[3]),
                              accent: cast(s32, state.stack[4])}
        }

        state.depth    = 0
        state.finished = true

    case Div:
        if state.depth >= 2 and state.stack[state.depth - 1] != 0
        {
            state.stack[state.depth - 2] /= state.stack[state.depth - 1]
            state.depth -= 1
        }

    case CallOtherSubr:
        execType1OtherSubr(state)

    case Pop:
        if state.resultDepth
        {
            state.resultDepth -= 1
            try state.push(state.results[state.resultDepth])
        }
        else
        {
            try state.push(0)
        }

    case SetCurrentPoint:
        if state.depth >= 2
        {
            state.x = state.stack[0]
            state.y = state.stack[1]
        }

        state.depth = 0

    default:
        state.depth = 0
    }
}

// Runs the reserved subroutines the language routes flex and hint replacement through.
private func execType1OtherSubr(state: *Type1State)
    where ends state.builder.work
{
    if state.depth < 2
    {
        state.depth = 0
        return
    }

    let other = cast(s32, state.stack[state.depth - 1])
    let count = Math.min(cast(u32, state.stack[state.depth - 2]), state.depth - 2)
    state.depth       -= 2
    state.resultDepth = 0
    switch other
    {
    case 1:
        state.flexing   = true
        state.flexCount = 0
        state.depth     -= count

    case 2:
        state.depth -= count

    case 0:
        state.emitFlex()
        state.depth -= count

        // The two pops that follow read back the point the flex ended on, in the order
        // `setcurrentpoint` expects to find its arguments.
        state.pushResult(state.y)
        state.pushResult(state.x)

    default:

        // Every other reserved subroutine is an identity: hint replacement passes the
        // number of the subroutine to call straight back through `pop`.
        for i in count
        {
            state.pushResult(state.stack[state.depth - 1 - i])
        }

        state.depth -= count
    }
}

func type1CharstringWidth(font: *const Type1Font, gid: u32)->f64 fail
{
    if gid >= font.charstrings.count
    {
        try fault(.GlyphIndex)
    }

    let code = font.codeOf(font.charstrings[gid])
    var pos  = 1_u64
    let lsb  = peekU8(code, 0)
    if lsb >= 32
    {
        discard try readType1Number(code, lsb, ref pos)
        let encodedWidth = peekU8(code, pos)
        if encodedWidth >= 32
        {
            pos += 1
            let width = try readType1Number(code, encodedWidth, ref pos)

            // A leading pair of operands followed by hsbw declares the width.
            if peekU8(code, pos) == CharstringOp.Hsbw
            {
                return cast(f64, width)
            }
        }
    }

    return try runType1Charstring(font, gid, null)
}

// Runs one Type 1 charstring and returns the advance width it declares.
//
// Pass a null `builder` to resolve the width alone, which stops at the sidebearing operator
// every charstring opens with. `depth` counts the composed glyphs around this one.
func runType1Charstring(font: *const Type1Font, gid: u32, builder: maybe *OutlineBuilder, depth: u32 = 0)->f64 fail
    where ends builder.work
{
    if gid >= font.charstrings.count
    {
        try fault(.GlyphIndex)
    }

    var state: Type1State
    state.font      = font
    state.draws     = builder != null
    state.widthOnly = builder == null

    // The state has the builder while it draws, and gives it back for the parts of a composed glyph.
    if builder
    {
        swap(ref state.builder, builder)
    }

    try execType1(ref state, font.codeOf(font.charstrings[gid]), 0)
    if builder
    {
        swap(ref state.builder, builder)
        builder.closeContour()
    }

    if builder and state.composed.isDeclared()
    {
        // A malformed glyph can name itself as one of its parts.
        if depth >= MaxCharstringDepth
        {
            try fault(.InvalidComposite)
        }

        let baseGid   = type1GlyphForStandardCode(font, cast(u8, state.composed.base))
        let accentGid = type1GlyphForStandardCode(font, cast(u8, state.composed.accent))
        if baseGid
        {
            discard try runType1Charstring(font, baseGid, builder, depth + 1)
        }

        // The accent is placed relative to the base glyph's own sidebearing, which is what
        // keeps a composed glyph aligned when the two parts were drawn with different ones.
        if accentGid
        {
            let first = builder.work.points.count
            discard try runType1Charstring(font, accentGid, builder, depth + 1)
            builder.translateFrom(first, state.composed.adx - state.accentSideBearing + state.sideBearingX, state.composed.ady)
        }
    }

    return state.width
}

func type1GlyphForStandardCode(font: *const Type1Font, code: u8)->u32 =>
    font.glyphIndexByName(standardEncodingName(code))
