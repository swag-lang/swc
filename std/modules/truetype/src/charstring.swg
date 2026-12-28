#global #[Swag.StrictSafety, Swag.NeverLocks]

using Swag, Core

// Operators that follow the escape byte of a Type 2 charstring.
namespace Type2Escape
{
    const And    = 3_u8
    const Or     = 4_u8
    const Not    = 5_u8
    const Abs    = 9_u8
    const Add    = 10_u8
    const Sub    = 11_u8
    const Div    = 12_u8
    const Neg    = 14_u8
    const Eq     = 15_u8
    const Drop   = 18_u8
    const Put    = 20_u8
    const Get    = 21_u8
    const IfElse = 22_u8
    const Random = 23_u8
    const Mul    = 24_u8
    const Sqrt   = 26_u8
    const Dup    = 27_u8
    const Exch   = 28_u8
    const Index  = 29_u8
    const Roll   = 30_u8
    const HFlex  = 34_u8
    const Flex   = 35_u8
    const HFlex1 = 36_u8
    const Flex1  = 37_u8
}

// Everything one run of a Type 2 charstring carries between its operators.
struct Type2State
{
    #[Swag.View]
    late font: *CffFont

    // What the operators draw, unless the width alone is asked.
    builder: OutlineBuilder
    draws:   bool

    #[Swag.View]
    late block: [..] const u8     // Bytes of the program, which the two lists of subroutines are in.

    #[Swag.View]
    late subrs: *const CffIndex

    stack:       [MaxCharstringStack] f64
    transient:   [32] f64
    randomState: u32 = 0x6D2B79F5
    depth:       u32
    x:           f64
    y:           f64
    stems:       u32
    width:       f64
    haveWidth:   bool
    widthOnly:   bool
    finished:    bool

    nominalWidth: f64

    // A composed glyph names its two parts through StandardEncoding and is assembled once
    // the charstring that requested it has ended.
    composed: ComposedGlyph
}

private impl Type2State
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

    // Consumes the optional width that may precede the first stack-clearing operator, and
    // returns the index the operator's own arguments start at.
    mtd takeWidth(expected: u32)->u32
    {
        if .haveWidth
        {
            return 0
        }

        .haveWidth = true
        if .depth <= expected
        {
            return 0
        }

        .width = .nominalWidth + .stack[0]
        return 1
    }

    // Stem operators take pairs, so an odd argument count is what reveals a leading width.
    mtd takeStemWidth()
    {
        if not .haveWidth
        {
            .haveWidth = true
            if (.depth & 1) != 0
            {
                .width = .nominalWidth + .stack[0]
            }
        }

        .stems += .depth / 2
        .depth = 0
    }

    mtd moveTo(x, y: f64)
    {
        .x = x
        .y = y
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
}

private struct Cff2CharstringState
{
    stack:   [MaxCff2CharstringStack] f64
    vsIndex: u32
    sawIndex, sawBlend: bool

    // Subroutine expansion is bounded independently of nesting depth.
    bytesLeft: u64 = 16 * 1024 * 1024
}

private impl Type2State
{
    mtd const checkPoint(x, y: f64) fail
    {
        if .draws
        {
            let scaled = Math.round(cast(Math.Simd.F64x2, [x, y]) * .builder.scale)
            if not Math.isFinite(scaled[0]) or
               not Math.isFinite(scaled[1]) or
               scaled[0] < Swag.S32.Min or
               scaled[0] > Swag.S32.Max or
               scaled[1] < Swag.S32.Min or
               scaled[1] > Swag.S32.Max
            {
                try fault(.InvalidPixelSize)
            }
        }
    }

    #[Swag.Inline]
    mtd drawMoveTo!{cff2: bool}(x, y: f64) fail
    {
        #static if cff2
        {
            try .checkPoint(x, y)
        }

        .moveTo(x, y)
    }

    #[Swag.Inline]
    mtd drawLineTo!{cff2: bool}(x, y: f64) fail
    {
        #static if cff2
        {
            try .checkPoint(x, y)
        }

        .lineTo(x, y)
    }

    #[Swag.Inline]
    mtd drawCurveTo!{cff2: bool}(c1x, c1y, c2x, c2y, x, y: f64) fail
    {
        #static if cff2
        {
            try .checkPoint(c1x, c1y)
            try .checkPoint(c2x, c2y)
            try .checkPoint(x, y)
        }

        .curveTo(c1x, c1y, c2x, c2y, x, y)
    }

    // Draws a curve from the displacement each of its points adds to the previous one.
    #[Swag.Inline]
    mtd drawCurveBy!{cff2: bool}(dx1, dy1, dx2, dy2, dx3, dy3: f64) fail
    {
        let c1x = .x + dx1
        let c1y = .y + dy1
        let c2x = c1x + dx2
        let c2y = c1y + dy2
        try .drawCurveTo!{cff2}(c1x, c1y, c2x, c2y, c2x + dx3, c2y + dy3)
    }

    // Draws the curve that six consecutive arguments describe.
    #[Swag.Inline]
    mtd drawCurveArguments!{cff2: bool}(stack: [..] const f64, first: u32) fail
    {
        let d = stack[first until first + 6]
        try .drawCurveBy!{cff2}(d[0], d[1], d[2], d[3], d[4], d[5])
    }
}

private func isCff2PathArity(op: u8, count: u32)->bool
{
    using CharstringOp
    switch op
    {
    case HStem, VStem, HStemHm, HintMask, CntrMask, VStemHm: return count % 2 == 0
    case HMoveTo, VMoveTo:                                   return count == 1
    case RMoveTo:                                            return count == 2
    case RLineTo:                                            return count >= 2 and count % 2 == 0
    case HLineTo, VLineTo:                                   return count > 0
    case RrCurveTo:                                          return count >= 6 and count % 6 == 0
    case RCurveLine:                                         return count >= 8 and (count - 2) % 6 == 0
    case RLineCurve:                                         return count >= 8 and count % 2 == 0
    case VvCurveTo, HhCurveTo, VhCurveTo, HvCurveTo:         return count >= 4 and count % 4 <= 1
    default:                                                 return true
    }
}

#[Swag.Inline]
private func pushType2Operand!{cff2: bool}(state: *Type2State, stack: [..] f64, value: f64) fail
{
    #static if cff2
    {
        if state.depth >= MaxCff2CharstringStack
        {
            try fault(.StackOverflow)
        }

        stack[state.depth] = value
        state.depth        += 1
    }
    else
    {
        discard stack
        try state.push(value)
    }
}

private func execType2!{cff2: bool}(state: *Type2State, code: [..] const u8, depth: u32, variations: maybe *Cff2CharstringState = null) fail
    where ends state.builder.work
{
    if depth >= MaxCharstringDepth
    {
        try fault(.NestedCalls)
    }

    using CharstringOp
    const StackLimit = cff2 ? MaxCff2CharstringStack : MaxCharstringStack
    let stack = cff2 ? cast([..] f64, variations!.stack) : cast([..] f64, state.stack)
    #static if cff2
    {
        if code.count > variations!.bytesLeft
        {
            try fault(.BrokenTable)
        }

        variations!.bytesLeft -= code.count
    }

    var pos = 0_u64
    while pos < code.count
    {
        let b0 = code[pos]
        pos += 1

        // Most coordinate operands occupy one byte. Keep the stack cursor local
        // until the next operator or multi-byte operand needs the updated depth.
        if b0 >= 32 and b0 <= 246
        {
            var operand = b0
            var count   = state.depth
            for
            {
                if count >= StackLimit
                {
                    state.depth = count
                    try fault(.StackOverflow)
                }

                stack[count] = cast(f64, cast(s32, operand) - 139)
                count        += 1
                if pos >= code.count
                {
                    break
                }

                operand = code[pos]
                if operand < 32 or operand > 246
                {
                    break
                }

                pos += 1
            }

            state.depth = count
            continue
        }

        if b0 >= 247 or b0 == ShortInt
        {
            #static if cff2
            {
                let operandBytes = b0 == ShortInt ? 2_u64 : (b0 == 255 ? 4_u64 : 1_u64)
                if code.count - pos < operandBytes
                {
                    try fault(.BrokenTable)
                }
            }

            if b0 == ShortInt
            {
                try pushType2Operand!{cff2}(state, stack, cast(f64, peekS16(code, pos)))
                pos += 2
            }
            else if b0 <= 254
            {
                try pushType2Operand!{cff2}(state, stack, cast(f64, shortCffInteger(b0, peekU8(code, pos))))
                pos += 1
            }
            else
            {
                // A 16.16 fixed-point literal, the only fractional operand the format has.
                try pushType2Operand!{cff2}(state, stack, cast(f64, (try readS32(code, pos))) / 65536.0)
                pos += 4
            }

            continue
        }

        #static if cff2
        {
            if not isCff2PathArity(b0, state.depth)
            {
                try fault(.BrokenTable)
            }
        }

        switch b0
        {
        case HStem, VStem, HStemHm, VStemHm:
            state.takeStemWidth()
            if state.widthOnly
            {
                return
            }

        case HintMask, CntrMask:
            state.takeStemWidth()
            if state.widthOnly
            {
                return
            }

            let maskBytes = cast(u64, (state.stems + 7)) / 8
            #static if cff2
            {
                if maskBytes > code.count - pos
                {
                    try fault(.BrokenTable)
                }
            }

            pos += maskBytes

        case RMoveTo, HMoveTo, VMoveTo:
            let count = b0 == RMoveTo ? 2_u32 : 1
            let base  = state.takeWidth(count)
            if state.widthOnly
            {
                return
            }

            if state.depth >= base + count
            {
                let dx = b0 == VMoveTo ? 0.0_f64 : stack[base]
                let dy = b0 == HMoveTo ? 0.0_f64 : stack[base + count - 1]
                try state.drawMoveTo!{cff2}(state.x + dx, state.y + dy)
            }

            state.depth = 0

        case RLineTo:
            var i = 0_u32
            while i + 1 < state.depth
            {
                try state.drawLineTo!{cff2}(state.x + stack[i], state.y + stack[i + 1])
                i += 2
            }

            state.depth = 0

        case HLineTo, VLineTo:
            var horizontal = b0 == HLineTo
            for i in state.depth
            {
                if horizontal
                {
                    try state.drawLineTo!{cff2}(state.x + stack[i], state.y)
                }
                else
                {
                    try state.drawLineTo!{cff2}(state.x, state.y + stack[i])
                }

                horizontal = not horizontal
            }

            state.depth = 0

        case RrCurveTo:
            var i = 0_u32
            while i + 5 < state.depth
            {
                try state.drawCurveArguments!{cff2}(stack, i)
                i += 6
            }

            state.depth = 0

        case RCurveLine:
            var i = 0_u32
            while state.depth >= i + 8
            {
                try state.drawCurveArguments!{cff2}(stack, i)
                i += 6
            }

            if i + 1 < state.depth
            {
                try state.drawLineTo!{cff2}(state.x + stack[i], state.y + stack[i + 1])
            }

            state.depth = 0

        case RLineCurve:
            var i = 0_u32
            while state.depth >= i + 8
            {
                try state.drawLineTo!{cff2}(state.x + stack[i], state.y + stack[i + 1])
                i += 2
            }

            if i + 5 < state.depth
            {
                try state.drawCurveArguments!{cff2}(stack, i)
            }

            state.depth = 0

        case VvCurveTo, HhCurveTo:

            // An odd count opens with the first curve's displacement across the main axis.
            var i      = state.depth & 1
            var across = i ? stack[0] : 0.0_f64
            while i + 3 < state.depth
            {
                if b0 == VvCurveTo
                {
                    try state.drawCurveBy!{cff2}(across, stack[i], stack[i + 1], stack[i + 2], 0, stack[i + 3])
                }
                else
                {
                    try state.drawCurveBy!{cff2}(stack[i], across, stack[i + 1], stack[i + 2], stack[i + 3], 0)
                }

                across = 0
                i      += 4
            }

            state.depth = 0

        case VhCurveTo, HvCurveTo:
            var horizontal = b0 == HvCurveTo
            var i = 0_u32
            while i + 3 < state.depth
            {
                // The very last group may carry a fifth argument that moves the axis the
                // alternation would otherwise leave untouched.
                let trailing = state.depth == i + 5 ? stack[i + 4] : 0.0_f64
                if horizontal
                {
                    try state.drawCurveBy!{cff2}(stack[i], 0, stack[i + 1], stack[i + 2], trailing, stack[i + 3])
                }
                else
                {
                    try state.drawCurveBy!{cff2}(0, stack[i], stack[i + 1], stack[i + 2], stack[i + 3], trailing)
                }

                horizontal = not horizontal
                i += 4
            }

            state.depth = 0

        case CallSubr, CallGsubr:
            if not state.depth
            {
                #static if cff2
                {
                    try fault(.InvalidReference)
                }

                break
            }

            state.depth -= 1
            let index = stack[state.depth]
            let table = b0 == CallSubr ? state.subrs : ref state.font.globalSubrs

            // CFF1 drops the fraction of a computed subroutine number, which CFF2 refuses.
            let number = (cff2 ? index : Math.trunc(index)) + subrBias(table.count())
            if number < 0 or number >= table.count() or Math.floor(number) != number
            {
                try fault(.InvalidReference)
            }

            try execType2!{cff2}(state, table.item(state.block, cast(u32, number)), depth + 1, variations)

            // The first stack-clearing operator fixes the width even inside a subroutine.
            if state.finished or (state.widthOnly and state.haveWidth)
            {
                return
            }

        case Return:
            #static if cff2
            {
                try fault(.BrokenTable)
            }

            return

        case EndChar:
            #static if cff2
            {
                try fault(.BrokenTable)
            }

            if not state.haveWidth
            {
                state.haveWidth = true
                if state.depth == 1 or state.depth == 5
                {
                    state.width = state.nominalWidth + stack[0]
                }
            }

            if state.widthOnly
            {
                state.finished = true
                return
            }

            // Four trailing arguments name an accented glyph built from two others.
            if state.depth >= 4
            {
                let base = state.depth - 4
                state.composed = {adx: stack[base],
                                  ady: stack[base + 1],
                                  base: cast(s32, stack[base + 2]),
                                  accent: cast(s32, stack[base + 3])}
            }

            state.depth    = 0
            state.finished = true
            return

        case Escape:
            let b1 = peekU8(code, pos)
            pos += 1
            #static if cff2
            {
                const FlexOperands = [7_u32, 13, 9, 11]
                if b1 < Type2Escape.HFlex or
                   b1 > Type2Escape.Flex1 or
                   state.depth != FlexOperands[b1 - Type2Escape.HFlex]
                {
                    try fault(.BrokenTable)
                }

                for index in state.depth
                {
                    state.stack[index] = stack[index]
                }
            }

            try execType2EscapeImpl!{cff2}(state, b1)

        case VsIndex:
            #static if cff2
            {
                let cursor = unwrap variations
                if state.depth != 1 or cursor.sawIndex or cursor.sawBlend
                {
                    try fault(.BrokenTable)
                }

                cursor.vsIndex = try cffUInt(stack[0])
                if cursor.vsIndex >= state.font.variations.data.count
                {
                    try fault(.BrokenTable)
                }

                cursor.sawIndex = true
            }

            state.depth = 0

        case Blend:
            #static if cff2
            {
                let cursor = unwrap variations
                let values = stack[0 until state.depth]
                state.depth     = cast(u32, try blendCff2Operands(state.block, ref state.font.variations, cursor.vsIndex, values))
                cursor.sawBlend = true
            }
            else
            {
                state.depth = 0
            }

        default:
            #static if cff2
            {
                try fault(.BrokenTable)
            }
            else
            {
                state.depth = 0
            }
        }

        #static if cff2
        {
            if state.draws and state.builder.work.points.count > Swag.S16.Max
            {
                try fault(.InvalidPixelSize)
            }
        }
        else
        {
            if state.draws
            {
                try checkPointCount(ref state.builder.work)
            }
        }
    }
}

// Runs the Type 2 escape operators for curves, arithmetic, logic, stack values, and random values.
func execType2Escape(state: *Type2State, op: u8) fail
    where ends state.builder.work
{
    try execType2EscapeImpl!{false}(state, op)
}

private func execType2EscapeImpl!{cff2: bool}(state: *Type2State, op: u8) fail
    where ends state.builder.work
{
    using Type2Escape
    let stack: [..] f64 = state.stack
    let depth = state.depth
    switch op
    {
    case And, Or, Add, Sub, Div, Eq, Mul:
        if depth < 2
        {
            break
        }

        let left  = stack[depth - 2]
        let right = stack[depth - 1]
        if op == Div and right == 0
        {
            break
        }

        state.depth -= 1
        let result = ref stack[depth - 2]
        switch op
        {
        case And: deref result = left != 0 and right != 0 ? 1.0 : 0.0
        case Or:  deref result = left != 0 or right != 0 ? 1.0 : 0.0
        case Eq:  deref result = left == right ? 1.0 : 0.0
        case Add: deref result = left + right
        case Sub: deref result = left - right
        case Mul: deref result = left * right
        case Div: deref result = left / right
        }

    case Not, Abs, Neg, Sqrt:
        if not depth
        {
            break
        }

        let value = ref stack[depth - 1]
        switch op
        {
        case Not:  deref value = deref value == 0 ? 1.0 : 0.0
        case Abs:  deref value = Math.abs(deref value)
        case Neg:  deref value = -(deref value)
        case Sqrt: deref value = Math.sqrt(Math.abs(deref value))
        }

    case HFlex:
        if depth >= 7
        {
            let startY = state.y
            try state.drawCurveBy!{cff2}(stack[0], 0, stack[1], stack[2], stack[3], 0)
            let c3x = state.x + stack[4]
            let c4x = c3x + stack[5]
            try state.drawCurveTo!{cff2}(c3x, state.y, c4x, startY, c4x + stack[6], startY)
        }

        state.depth = 0

    case Flex:
        if depth >= 13
        {
            try state.drawCurveArguments!{cff2}(stack, 0)
            try state.drawCurveArguments!{cff2}(stack, 6)
        }

        state.depth = 0

    case HFlex1:
        if depth >= 9
        {
            let startY = state.y
            try state.drawCurveBy!{cff2}(stack[0], stack[1], stack[2], stack[3], stack[4], 0)
            let c3x = state.x + stack[5]
            let c4x = c3x + stack[6]
            try state.drawCurveTo!{cff2}(c3x, state.y, c4x, state.y + stack[7], c4x + stack[8], startY)
        }

        state.depth = 0

    case Flex1:
        if depth >= 11
        {
            let startX = state.x
            let startY = state.y
            var sumX, sumY: f64
            for i in 5_u32
            {
                sumX += stack[i * 2]
                sumY += stack[i * 2 + 1]
            }

            try state.drawCurveArguments!{cff2}(stack, 0)
            let c3x = state.x + stack[6]
            let c3y = state.y + stack[7]
            let c4x = c3x + stack[8]
            let c4y = c3y + stack[9]

            // The last argument moves along whichever axis the flex travelled furthest on;
            // the other returns exactly to where the flex began.
            let horizontal = Math.abs(sumX) > Math.abs(sumY)
            let endX       = horizontal ? c4x + stack[10] : startX
            let endY       = horizontal ? startY : c4y + stack[10]
            try state.drawCurveTo!{cff2}(c3x, c3y, c4x, c4y, endX, endY)
        }

        state.depth = 0

    case Drop:
        if depth
        {
            state.depth -= 1
        }

    case Dup:
        if depth
        {
            try state.push(stack[depth - 1])
        }

    case Exch:
        if depth >= 2
        {
            swap(ref stack[depth - 2], ref stack[depth - 1])
        }

    case Index:

        // The number is replaced by the operand it designates, counted from the one below it.
        if depth >= 2
        {
            let requested = cast(s32, stack[depth - 1])
            let index     = cast(u32, Math.clamp(requested, 0, cast(s32, depth - 2)))
            stack[depth - 1] = stack[depth - 2 - index]
        }
        else
        {
            state.depth = 0
        }

    case Roll:
        if depth >= 2
        {
            let requestedCount = cast(s32, stack[depth - 2])
            let rotation       = cast(s32, stack[depth - 1])
            state.depth -= 2
            if requestedCount > 1 and cast(u32, requestedCount) <= state.depth
            {
                let count = cast(u32, requestedCount)
                let base  = stack[state.depth - count until state.depth]
                var values: [MaxCharstringStack] f64
                Slice.copy(values[0 until count], base)

                let shift = rotation % requestedCount
                let first = cast(u32, shift < 0 ? shift + requestedCount : shift)
                for i in count
                {
                    base[(first + i) % count] = values[i]
                }
            }
        }

    case Put:
        if depth >= 2
        {
            let slot = cast(s32, stack[depth - 1])
            if slot >= 0 and slot < state.transient.count
            {
                state.transient[slot] = stack[depth - 2]
            }

            state.depth -= 2
        }

    case Get:
        if depth
        {
            let slot = cast(s32, stack[depth - 1])
            stack[depth - 1] = slot >= 0 and slot < state.transient.count ? state.transient[slot] : 0.0
        }

    case IfElse:
        if depth >= 4
        {
            let values = stack[depth - 4 until depth]
            values[0]   = values[2] <= values[3] ? values[0] : values[1]
            state.depth -= 3
        }

    case Random:

        // Repeatable output keeps a glyph stable across renders while satisfying the
        // Type 2 requirement that the generated value lies strictly between zero and one.
        var value = state.randomState
        value ^= value << 13
        value ^= value >> 17
        value ^= value << 5
        state.randomState = value
        try state.push((cast(f64, value) + 0.5) / 4294967296.0)

    default:
        state.depth = 0
    }
}

private enum Type2WidthResult
{
    Resume
    Default
    Explicit
    Interpret
}

private struct Type2WidthStack
{
    values: [MaxCharstringStack] f64
    count:  u32
}

// Reads the literal operators and subroutine calls that introduce most glyph widths.
// Programs that compute operands use the full interpreter.
private func resolveType2Width(block, code: [..] const u8, localSubrs, globalSubrs: *const CffIndex, stack: *Type2WidthStack, depth: u32)->Type2WidthResult
{
    if depth >= MaxCharstringDepth
    {
        return .Interpret
    }

    using CharstringOp
    var pos = 0_u64
    while pos < code.count
    {
        let first = code[pos]
        pos += 1
        if first >= 32 or first == ShortInt
        {
            if stack.count >= MaxCharstringStack
            {
                return .Interpret
            }

            var value: f64
            if first >= 32 and first <= 254
            {
                if first > 246 and pos == code.count
                {
                    return .Interpret
                }

                value = cast(f64, shortCffInteger(first, first > 246 ? code[pos] : 0))
                pos   += first > 246 ? 1 : 0
            }
            else
            {
                let length = first == ShortInt ? 2_u64 : 4_u64
                if length > code.count - pos
                {
                    return .Interpret
                }

                value = first == ShortInt ? cast(f64, Math.readBigEndian!{s16}(code, pos)) :
                        cast(f64, Math.readBigEndian!{s32}(code, pos)) / 65536.0
                pos += length
            }

            stack.values[stack.count] = value
            stack.count += 1
            continue
        }

        switch first
        {
        case HStem, VStem, HStemHm, HintMask, CntrMask, VStemHm:
            return stack.count & 1 ? .Explicit : .Default

        case VMoveTo, HMoveTo:
            return stack.count > 1 ? .Explicit : .Default

        case RMoveTo:
            return stack.count > 2 ? .Explicit : .Default

        case EndChar:
            return stack.count == 1 or stack.count == 5 ? .Explicit : .Default

        case CallSubr, CallGsubr:
            if not stack.count
            {
                continue
            }

            stack.count -= 1
            let table = first == CallSubr ? localSubrs : globalSubrs
            let index = cast(s32, stack.values[stack.count]) + subrBias(table.count())
            if index < 0 or cast(u32, index) >= table.count()
            {
                return .Interpret
            }

            let answer = resolveType2Width(block, table.item(block, cast(u32, index)), localSubrs, globalSubrs, stack, depth + 1)
            if answer != .Resume
            {
                return answer
            }

        case Return:
            return .Resume

        default:
            return .Interpret
        }
    }

    return .Resume
}

func type2CharstringWidth(font: *CffFont, gid: u32)->f64 fail
    where locks FontPart
{
    if gid >= font.charStrings.count()
    {
        try fault(.GlyphIndex)
    }

    let privateDict = font.privateFor(gid)
    var stack: Type2WidthStack
    let answer      = resolveType2Width(font.block(), font.charstring(gid), ref privateDict.subrs, ref font.globalSubrs, ref stack, 0)
    switch #complete answer
    {
    case .Explicit:         return privateDict.nominalWidth + stack.values[0]
    case .Default, .Resume: return privateDict.defaultWidth
    case .Interpret:        return try runType2Charstring(font, gid, null)
    }
}

private func runCff2Charstring(state: *Type2State, code: [..] const u8, vsIndex: u32) fail
    where ends state.builder.work
{
    var variations: Cff2CharstringState
    variations.vsIndex = vsIndex
    state.haveWidth    = true
    try execType2!{true}(state, code, 0, ref variations)
    if state.depth
    {
        try fault(.BrokenTable)
    }

    if state.draws
    {
        state.builder.closeContour()
        let points = ref state.builder.work.points
        if points.count > 1
        {
            // The points can fit individually while the slot's width or height cannot.
            let bounds = computePointBounds(points.toSlice())
            if cast(s64, bounds.maxX) - bounds.minX > Swag.S32.Max or
               cast(s64, bounds.maxY) - bounds.minY > Swag.S32.Max
            {
                try fault(.InvalidPixelSize)
            }
        }
    }
}

// Runs one Type 2 charstring and returns the advance width its font declares for the glyph.
//
// Pass a null `builder` to resolve the width alone, which stops at the first stack-clearing
// operator instead of interpreting the whole outline. `depth` counts the composed glyphs around this one.
func runType2Charstring(font: *CffFont, gid: u32, builder: maybe *OutlineBuilder, depth: u32 = 0)->f64 fail
    where ends builder.work
    where locks FontPart
{
    if gid >= font.charStrings.count()
    {
        try fault(.GlyphIndex)
    }

    let glyphPrivate = font.privateFor(gid)
    with var state: Type2State
    {
        .font         = font
        .block        = font.block()
        .subrs        = ref glyphPrivate.subrs
        .nominalWidth = glyphPrivate.nominalWidth
        .width        = glyphPrivate.defaultWidth
        .draws        = builder != null
        .widthOnly    = builder == null
    }

    // The state has the builder while it draws, and gives it back for the parts of a composed glyph.
    if builder
    {
        swap(ref state.builder, builder)
    }

    let code = font.charstring(gid)
    if font.isCff2
    {
        try runCff2Charstring(ref state, code, glyphPrivate.vsIndex)
        if builder
        {
            swap(ref state.builder, builder)
        }

        return 0.0
    }

    try execType2!{false}(ref state, code, 0)
    if builder
    {
        swap(ref state.builder, builder)
        builder.closeContour()
    }

    // A composed glyph is drawn as its base plus its accent, placed by the offsets the
    // charstring ended with. Both parts are named through StandardEncoding, never by index.
    if builder and state.composed.isDeclared()
    {
        // A malformed glyph can name itself as one of its parts.
        if depth >= MaxCharstringDepth
        {
            try fault(.InvalidComposite)
        }

        let baseGid   = cffGlyphForStandardCode(font, cast(u8, state.composed.base))
        let accentGid = cffGlyphForStandardCode(font, cast(u8, state.composed.accent))
        if baseGid
        {
            discard try runType2Charstring(font, baseGid, builder, depth + 1)
        }

        if accentGid
        {
            let first = builder.work.points.count
            discard try runType2Charstring(font, accentGid, builder, depth + 1)
            builder.translateFrom(first, state.composed.adx, state.composed.ady)
        }
    }

    return state.width
}

// Resolves the glyph a composed character names, which is always a StandardEncoding code.
func cffGlyphForStandardCode(font: *CffFont, code: u8)->u32
    where locks FontPart => font.glyphIndexByName(standardEncodingName(code))
