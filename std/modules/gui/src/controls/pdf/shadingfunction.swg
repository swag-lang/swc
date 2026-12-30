#global namespace Pdf

using Core, Core.Math

enum FunctionKind
{
    Sampled
    Exponential
    Stitching
    Calculator
}

enum CalculatorOp
{
    Push
    Block
    If
    IfElse
    Abs
    Add
    Atan
    Ceiling
    Cos
    Cvi
    Cvr
    Div
    Exp
    Floor
    Idiv
    Ln
    Log
    Mod
    Mul
    Neg
    Round
    Sin
    Sqrt
    Sub
    Truncate
    And
    BitShift
    Eq
    False
    Ge
    Gt
    Le
    Lt
    Ne
    Not
    Or
    True
    Xor
    Copy
    Dup
    Exch
    Index
    Pop
    Roll
}

// A value of the calculator: an integer, a real or a boolean, all held as doubles.
enum CalculatorKind
{
    Integer
    Real
    Boolean
}

struct CalculatorValue
{
    number: f64
    kind:   CalculatorKind
}

struct CalculatorInstruction
{
    op:     CalculatorOp
    value:  CalculatorValue     // The operand of a push.
    target: u32     // Where the code after a block continues.
}

struct FunctionNode
{
    kind:     FunctionKind
    domain:   [2] f64
    range:    [8] f64
    hasRange: bool
    outputs:  u64

    // Sampled: one input, `size` samples of `outputs` values.
    size:    u64
    bits:    u32
    encode:  [2] f64
    decode:  [8] f64
    samples: Array!{u8}

    // Exponential.
    start, last: [4] f64
    exponent:    f64

    // Stitching: `children` are indexes of the function's tree, `encodes` two per child.
    children: Array!{u32}
    bounds:   Array!{f64}
    encodes:  Array!{f64}

    // Calculator.
    program: Array!{CalculatorInstruction}
}

private const MaxFunctionNodes = 64_u64
private const MaxFunctionDepth = 4_u64
private const MaxSamples       = 65_536_u64
private const MaxProgram       = 2048_u64
private const MaxStack         = 100_u64

// A PDF function of one input and as many outputs as a shading's color space has components.
//
// Types 0 (sampled), 2 (exponential), 3 (stitching, of any functions) and 4 (PostScript
// calculator) are read. [[ShadingFunction.approximate]] turns the function into a stitching of
// linear pieces, which is what a shading brush and the writer represent.
internal struct ShadingFunction
{
    nodes: Array!{FunctionNode}
}

private func readFunctionNumbers(parser: *PdfParser, node: u32, target: [..] f64)->bool
{
    if node == InvalidNode or
       parser.nodes[node].kind != .Array or
       parser.nodes[node].values.count != target.count
    {
        return false
    }

    for raw, index in parser.nodes[node].values
    {
        let value = parser.number(raw, Swag.F64.NaN)
        if not Math.isFinite(value)
        {
            return false
        }

        target[index] = value
    }

    return true
}

// Returns the `bits`-wide sample at `index` of a table packed most significant bit first.
internal func functionSample(data: [..] const u8, index: u64, bits: u32)->u32
{
    let start  = index * bits
    let prefix = start % 8
    let count  = (prefix + bits + 7) / 8
    var value: u64
    for byte in start / 8 until start / 8 + count
    {
        value = (value << 8) | data[byte]
    }

    return cast(u32, (value >> (count * 8 - prefix - bits)) & ((1_u64 << bits) - 1))
}

// Compiles the program between the braces starting at `position`. A block is a `Block`
// instruction that jumps over the code it holds; `if` and `ifelse` run the blocks they find.
private func compileCalculator(bytes: [..] const u8, program: *Array!{CalculatorInstruction})->bool
{
    var position = 0_u64
    var open:  Array!{u32}
    var depth: s32
    while position < bytes.count
    {
        let byte = bytes[position]
        if byte == '%'
        {
            while position < bytes.count and bytes[position] != '\n' and bytes[position] != '\r'
            {
                position += 1
            }

            continue
        }

        if isWhite(byte)
        {
            position += 1
            continue
        }

        if program.count >= MaxProgram
        {
            return false
        }

        var instruction: CalculatorInstruction
        if byte == '{'
        {
            instruction.op = .Block
            open.add(cast(u32, program.count))
            depth += 1
            program.add(instruction)
            position += 1
            continue
        }

        if byte == '}'
        {
            if not open.count
            {
                // The closing brace of the whole program.
                position += 1
                break
            }

            let block = open.back()
            open.removeBack()
            program.toSlice()[block].target = cast(u32, program.count)
            position += 1
            continue
        }

        let start = position
        while position < bytes.count and
              not isWhite(bytes[position]) and
              bytes[position] != '{' and
              bytes[position] != '}' and
              bytes[position] != '%'
        {
            position += 1
        }

        let word = Swag.makeString(bytes.buffer + start, position - start)
        switch word
        {
        case "if":
            instruction.op = .If

        case "ifelse":
            instruction.op = .IfElse

        case "abs":
            instruction.op = .Abs

        case "add":
            instruction.op = .Add

        case "atan":
            instruction.op = .Atan

        case "ceiling":
            instruction.op = .Ceiling

        case "cos":
            instruction.op = .Cos

        case "cvi":
            instruction.op = .Cvi

        case "cvr":
            instruction.op = .Cvr

        case "div":
            instruction.op = .Div

        case "exp":
            instruction.op = .Exp

        case "floor":
            instruction.op = .Floor

        case "idiv":
            instruction.op = .Idiv

        case "ln":
            instruction.op = .Ln

        case "log":
            instruction.op = .Log

        case "mod":
            instruction.op = .Mod

        case "mul":
            instruction.op = .Mul

        case "neg":
            instruction.op = .Neg

        case "round":
            instruction.op = .Round

        case "sin":
            instruction.op = .Sin

        case "sqrt":
            instruction.op = .Sqrt

        case "sub":
            instruction.op = .Sub

        case "truncate":
            instruction.op = .Truncate

        case "and":
            instruction.op = .And

        case "bitshift":
            instruction.op = .BitShift

        case "eq":
            instruction.op = .Eq

        case "false":
            instruction.op = .False

        case "ge":
            instruction.op = .Ge

        case "gt":
            instruction.op = .Gt

        case "le":
            instruction.op = .Le

        case "lt":
            instruction.op = .Lt

        case "ne":
            instruction.op = .Ne

        case "not":
            instruction.op = .Not

        case "or":
            instruction.op = .Or

        case "true":
            instruction.op = .True

        case "xor":
            instruction.op = .Xor

        case "copy":
            instruction.op = .Copy

        case "dup":
            instruction.op = .Dup

        case "exch":
            instruction.op = .Exch

        case "index":
            instruction.op = .Index

        case "pop":
            instruction.op = .Pop

        case "roll":
            instruction.op = .Roll

        default:
            let first = bytes[start]
            if not (isDigit(first) or first == '.' or first == '+' or first == '-')
            {
                return false
            }

            instruction.op           = .Push
            instruction.value.number = catch StrConv.toF64(word) { return false }
            instruction.value.kind   = .Integer
            for index in word.count
            {
                if word[index] == '.' or word[index] == 'e' or word[index] == 'E'
                {
                    instruction.value.kind = .Real
                }
            }

            if not Math.isFinite(instruction.value.number)
            {
                return false
            }
        }

        program.add(instruction)
    }

    return not open.count
}

private struct CalculatorState
{
    stack:  [MaxStack] CalculatorValue
    height: u64
    blocks: [8] struct {start, end: u32}
    held:   u64
    failed: bool
}

private impl CalculatorState
{
    mtd push(number: f64, kind: CalculatorKind)
    {
        if .height == MaxStack
        {
            .failed = true
            return
        }

        .stack[.height] = {number, kind}
        .height         += 1
    }

    mtd pop()->CalculatorValue
    {
        if not .height
        {
            .failed = true
            return {}
        }

        .height -= 1
        return .stack[.height]
    }
}

// Runs the instructions of `program` from `first` up to `last`.
private func runCalculator(program: [..] const CalculatorInstruction, first, last: u32, state: *CalculatorState, nesting: u32 = 0)
{
    if nesting > 8
    {
        state.failed = true
        return
    }

    let blocksBefore = state.held
    var at = first
    while at < last and not state.failed
    {
        let instruction = program[at]
        at += 1
        switch instruction.op
        {
        case .Push:
            state.push(instruction.value.number, instruction.value.kind)

        case .Block:
            if state.held == 8
            {
                state.failed = true
                return
            }

            state.blocks[state.held] = {at, instruction.target}
            state.held += 1
            at         = instruction.target

        case .If:
            let condition = state.pop()
            if state.held == blocksBefore
            {
                state.failed = true
                return
            }

            state.held -= 1
            let block = state.blocks[state.held]
            if condition.number != 0
            {
                runCalculator(program, block.start, block.end, state, nesting + 1)
            }

        case .IfElse:
            let condition = state.pop()
            if state.held < blocksBefore + 2
            {
                state.failed = true
                return
            }

            state.held -= 2
            let yes = state.blocks[state.held]
            let no  = state.blocks[state.held + 1]
            if condition.number != 0
            {
                runCalculator(program, yes.start, yes.end, state, nesting + 1)
            }
            else
            {
                runCalculator(program, no.start, no.end, state, nesting + 1)
            }

        case .Abs, .Ceiling, .Floor, .Neg, .Round, .Truncate:
            var value = state.pop()
            switch instruction.op
            {
            case .Abs:     value.number = Math.abs(value.number)
            case .Ceiling: value.number = Math.ceil(value.number)
            case .Floor:   value.number = Math.floor(value.number)
            case .Neg:     value.number = -value.number
            case .Round:   value.number = Math.floor(value.number + 0.5)
            default:       value.number = Math.trunc(value.number)
            }

            state.push(value.number, value.kind)

        case .Cvi:
            let value = state.pop()
            state.push(Math.trunc(value.number), .Integer)

        case .Cvr:
            let value = state.pop()
            state.push(value.number, .Real)

        case .Sqrt, .Ln, .Log, .Sin, .Cos:
            let value = state.pop()
            var result: f64
            switch instruction.op
            {
            case .Sqrt: result = value.number < 0 ? 0.0 : Math.sqrt(value.number)
            case .Ln:   result = value.number <= 0 ? 0.0 : Math.log(value.number)
            case .Log:  result = value.number <= 0 ? 0.0 : Math.log10(value.number)
            case .Sin:  result = Math.sin(value.number * 0.017453292519943295)
            default:    result = Math.cos(value.number * 0.017453292519943295)
            }

            state.push(result, .Real)

        case .Add, .Sub, .Mul, .Div, .Idiv, .Mod, .Atan, .Exp, .BitShift:
            let b    = state.pop()
            let a    = state.pop()
            var kind = a.kind == .Integer and b.kind == .Integer ? CalculatorKind.Integer : CalculatorKind.Real
            var result: f64
            switch instruction.op
            {
            case .Add:
                result = a.number + b.number

            case .Sub:
                result = a.number - b.number

            case .Mul:
                result = a.number * b.number

            case .Div:
                kind   = .Real
                result = b.number == 0 ? 0.0 : a.number / b.number

            case .Idiv:
                kind   = .Integer
                result = Math.trunc(b.number) == 0 ? 0.0 : Math.trunc(a.number / b.number)

            case .Mod:
                kind   = .Integer
                result = Math.trunc(b.number) == 0 ? 0.0 : a.number - Math.trunc(a.number / b.number) * b.number

            case .Atan:
                kind   = .Real
                result = Math.atan2(a.number, b.number) * 57.29577951308232
                if result < 0
                {
                    result += 360
                }

            case .Exp:
                kind   = .Real
                result = Math.pow(a.number, b.number)

            default:
                kind = .Integer
                let amount = cast(s64, b.number)
                let value  = cast(s64, a.number)
                result = amount >= 0 ? cast(f64, cast(s32, value << Math.min(amount, 31))) : cast(f64, value >> Math.min(-amount, 31))
            }

            if not Math.isFinite(result)
            {
                state.failed = true
                return
            }

            state.push(result, kind)

        case .And, .Or, .Xor:
            let b = state.pop()
            let a = state.pop()
            let x = cast(s64, a.number)
            let y = cast(s64, b.number)
            var result: s64
            switch instruction.op
            {
            case .And: result = x & y
            case .Or:  result = x | y
            default:   result = x ^ y
            }

            if a.kind == .Boolean and b.kind == .Boolean
            {
                state.push(result != 0 ? 1.0 : 0.0, .Boolean)
            }
            else
            {
                state.push(cast(f64, result), .Integer)
            }

        case .Not:
            let value = state.pop()
            if value.kind == .Boolean
            {
                state.push(value.number != 0 ? 0.0 : 1.0, .Boolean)
            }
            else
            {
                state.push(cast(f64, ~cast(s32, value.number)), .Integer)
            }

        case .Eq, .Ne, .Ge, .Gt, .Le, .Lt:
            let b = state.pop()
            let a = state.pop()
            var yes: bool
            switch instruction.op
            {
            case .Eq: yes = a.number == b.number
            case .Ne: yes = a.number != b.number
            case .Ge: yes = a.number >= b.number
            case .Gt: yes = a.number > b.number
            case .Le: yes = a.number <= b.number
            default:  yes = a.number < b.number
            }

            state.push(yes ? 1.0 : 0.0, .Boolean)

        case .True:
            state.push(1, .Boolean)

        case .False:
            state.push(0, .Boolean)

        case .Dup:
            if not state.height
            {
                state.failed = true
                return
            }

            let top = state.stack[state.height - 1]
            state.push(top.number, top.kind)

        case .Exch:
            let b = state.pop()
            let a = state.pop()
            state.push(b.number, b.kind)
            state.push(a.number, a.kind)

        case .Pop:
            discard state.pop()

        case .Copy:
            let count = cast(u64, Math.max(state.pop().number, 0.0))
            if count > state.height or state.height + count > MaxStack
            {
                state.failed = true
                return
            }

            for index in count
            {
                state.stack[state.height + index] = state.stack[state.height - count + index]
            }

            state.height += count

        case .Index:
            let depth = cast(u64, Math.max(state.pop().number, 0.0))
            if depth >= state.height
            {
                state.failed = true
                return
            }

            let value = state.stack[state.height - 1 - depth]
            state.push(value.number, value.kind)

        case .Roll:
            let shift = cast(s64, state.pop().number)
            let count = cast(u64, Math.max(state.pop().number, 0.0))
            if count > state.height
            {
                state.failed = true
                return
            }

            if count > 1
            {
                var rolled: [MaxStack] CalculatorValue
                let base  = state.height - count
                let steps = cast(u64, ((shift % cast(s64, count)) + cast(s64, count)) % cast(s64, count))
                for index in count
                {
                    rolled[(index + steps) % count] = state.stack[base + index]
                }

                for index in count
                {
                    state.stack[base + index] = rolled[index]
                }
            }
        }
    }
}

internal impl FunctionNode
{
    // Evaluates the function for one input and writes `outputs` values.
    mtd const evaluate(tree: *const ShadingFunction, input: f64, output: [..] f64, depth = 0_u64)
    {
        let x = Math.clamp(input, .domain[0], .domain[1])
        switch .kind
        {
        case .Exponential:
            let power = .exponent == 1 ? x : Math.pow(x, .exponent)
            for channel in .outputs
            {
                output[channel] = .start[channel] + power * (.last[channel] - .start[channel])
            }

        case .Sampled:
            let span    = .domain[1] - .domain[0]
            let ratio   = span > 0 ? (x - .domain[0]) / span : 0.0
            let end     = cast(f64, .size - 1)
            let indexed = Math.clamp(.encode[0] + ratio * (.encode[1] - .encode[0]), 0.0, end)
            let left    = cast(u64, indexed)
            let right   = Math.min(left + 1, .size - 1)
            let portion = indexed - cast(f64, left)
            let maximum = cast(f64, (1_u64 << .bits) - 1)
            for channel in .outputs
            {
                let lower      = cast(f64, functionSample(.samples.toSlice(), left * .outputs + channel, .bits))
                let upper      = cast(f64, functionSample(.samples.toSlice(), right * .outputs + channel, .bits))
                let normalized = (lower + portion * (upper - lower)) / maximum
                output[channel] = .decode[channel * 2] + normalized * (.decode[channel * 2 + 1] - .decode[channel * 2])
            }

        case .Stitching:
            var piece = 0_u64
            while piece < .bounds.count and x >= .bounds[piece]
            {
                piece += 1
            }

            // The last piece owns the end of the domain, which a bound may equal.
            let low   = piece ? .bounds[piece - 1] : .domain[0]
            let high  = piece < .bounds.count ? .bounds[piece] : .domain[1]
            let start = .encodes[piece * 2]
            let end   = .encodes[piece * 2 + 1]
            let local = high > low ? start + (x - low) * (end - start) / (high - low) : start
            if depth < MaxFunctionDepth
            {
                tree.nodes[.children[piece]].evaluate(tree, local, output, depth + 1)
            }

        case .Calculator:
            var state: CalculatorState
            state.push(x, .Real)
            runCalculator(.program.toSlice(), 0, cast(u32, .program.count), ref state)
            for channel in .outputs
            {
                // The outputs are the top of the stack, the last one on top.
                if state.failed or state.height < .outputs
                {
                    output[channel] = 0
                }
                else
                {
                    output[channel] = state.stack[state.height - .outputs + channel].number
                }
            }
        }

        if .hasRange
        {
            for channel in .outputs
            {
                output[channel] = Math.clamp(output[channel], .range[channel * 2], .range[channel * 2 + 1])
            }
        }
    }
}

// Reads the function `node` into `tree` and returns its index, or -1 when it is not usable.
private func readFunctionNode(parser: *PdfParser, node: u32, outputs: u64, tree: *ShadingFunction, depth: u64)->s64
{
    if node == InvalidNode or depth > MaxFunctionDepth or tree.nodes.count >= MaxFunctionNodes
    {
        return -1
    }

    var result: FunctionNode
    result.outputs = outputs
    result.range   = [0.0, 1.0, 0.0, 1.0, 0.0, 1.0, 0.0, 1.0]
    let kind = parser.integer(parser.dict(node, "FunctionType"), -1)
    if not readFunctionNumbers(parser, parser.dict(node, "Domain"), result.domain) or result.domain[0] > result.domain[1]
    {
        return -1
    }

    let rangeNode = parser.dictRaw(node, "Range")
    if rangeNode != InvalidNode
    {
        if not readFunctionNumbers(parser, parser.resolve(rangeNode), result.range[until outputs * 2])
        {
            return -1
        }

        result.hasRange = true
    }

    switch kind
    {
    case 0:
        result.kind = .Sampled
        let sizes = parser.dict(node, "Size")
        var size: [1] f64
        if rangeNode == InvalidNode or not readFunctionNumbers(parser, sizes, size)
        {
            return -1
        }

        let bits = parser.integer(parser.dict(node, "BitsPerSample"), 0)
        if size[0] < 1 or
           size[0] > cast(f64, MaxSamples) or
           (bits != 1 and
            bits != 2 and
            bits != 4 and
            bits != 8 and
            bits != 12 and
            bits != 16 and
            bits != 24 and
            bits != 32)
        {
            return -1
        }

        result.size   = cast(u64, size[0])
        result.bits   = cast(u32, bits)
        result.encode = [0.0, cast(f64, result.size - 1)]
        let encodeNode = parser.dict(node, "Encode")
        if encodeNode != InvalidNode and not readFunctionNumbers(parser, encodeNode, result.encode)
        {
            return -1
        }

        result.decode = result.range
        let decodeNode = parser.dict(node, "Decode")
        if decodeNode != InvalidNode and not readFunctionNumbers(parser, decodeNode, result.decode[until outputs * 2])
        {
            return -1
        }

        let needed = (result.size * outputs * result.bits + 7) / 8
        result.samples = #move catch parser.decodeStream(node, maxOutputSize: MaxSamples * outputs * 4 + 16) { return -1 }
        if result.samples.count < needed
        {
            return -1
        }

    case 2:
        result.kind  = .Exponential
        result.start = [0.0, 0.0, 0.0, 0.0]
        result.last  = [1.0, 1.0, 1.0, 1.0]
        let c0 = parser.dictRaw(node, "C0")
        let c1 = parser.dictRaw(node, "C1")
        if (c0 != InvalidNode and not readFunctionNumbers(parser, parser.resolve(c0), result.start[until outputs])) or
           (c1 != InvalidNode and not readFunctionNumbers(parser, parser.resolve(c1), result.last[until outputs])) or
           (outputs != 1 and (c0 == InvalidNode or c1 == InvalidNode))
        {
            return -1
        }

        result.exponent = parser.number(parser.dict(node, "N"), Swag.F64.NaN)
        if not Math.isFinite(result.exponent) or (result.exponent != Math.trunc(result.exponent) and result.domain[0] < 0)
        {
            return -1
        }

    case 3:
        result.kind = .Stitching
        let functions = parser.dict(node, "Functions")
        if functions == InvalidNode or
           parser.nodes[functions].kind != .Array or
           result.domain[0] >= result.domain[1]
        {
            return -1
        }

        let count = parser.nodes[functions].values.count
        if not count or count > 256
        {
            return -1
        }

        result.bounds.resize(count - 1)
        result.encodes.resize(count * 2)
        if (count > 1 and not readFunctionNumbers(parser, parser.dict(node, "Bounds"), result.bounds.toSlice())) or
           not readFunctionNumbers(parser, parser.dict(node, "Encode"), result.encodes.toSlice())
        {
            return -1
        }

        var previous = result.domain[0]
        for bound in result.bounds
        {
            if bound < previous or bound > result.domain[1]
            {
                return -1
            }

            previous = bound
        }

        // The node takes its slot before its children, so that their indexes stay valid.
        let slot = cast(s64, tree.nodes.count)
        tree.nodes.add({})
        for index in count
        {
            let child = readFunctionNode(parser, parser.resolve(parser.nodes[functions].values[index]), outputs, tree, depth + 1)
            if child < 0
            {
                return -1
            }

            result.children.add(cast(u32, child))
        }

        tree.nodes[slot] = #move result
        return slot

    case 4:
        result.kind = .Calculator
        if rangeNode == InvalidNode
        {
            return -1
        }

        let program = catch parser.decodeStream(node, maxOutputSize: MaxProgram * 16) { return -1 }
        let text    = program.toSlice()
        var first   = 0_u64
        while first < text.count and isWhite(text[first])
        {
            first += 1
        }

        if first == text.count or text[first] != '{'
        {
            return -1
        }

        if not compileCalculator(text[first + 1 to], ref result.program)
        {
            return -1
        }

    default:
        return -1
    }

    tree.nodes.add(#move result)
    return cast(s64, tree.nodes.count - 1)
}

// Builds the stitching of linear pieces that follows a function.
private struct ShadingApproximation
{
    channels: u64
    bounds:   Array!{f64}
    values:   Array!{#type [4] f64}     // The value at each end of each piece: piece `i` runs from `values[i]` to `values[i + 1]`.
}

private const MaxApproximatePieces = 256_u64
private const ApproximateSplits    = 64_u64
private const ApproximateError     = 1.0 / 256.0

private impl ShadingApproximation
{
    // Splits `[lower, upper]` until a straight line follows the function at the middle and quarter points.
    mtd divide(tree: *const ShadingFunction, lower, upper: f64, start, end: [4] f64, depth: u64)
    {
        var middle: [4] f64
        tree.sample((lower + upper) * 0.5, .channels, middle)
        var worst = 0.0
        for channel in .channels
        {
            worst = Math.max(worst, cast(f32, Math.abs(middle[channel] - (start[channel] + end[channel]) * 0.5)))
        }

        // Every split adds a piece; keep room for the intervals still waiting.
        if worst > ApproximateError and depth < 14 and .bounds.count + 1 < MaxApproximatePieces
        {
            .divide(tree, lower, (lower + upper) * 0.5, start, middle, depth + 1)
            .divide(tree, (lower + upper) * 0.5, upper, middle, end, depth + 1)
            return
        }

        .bounds.add(upper)
        .values.add(end)
    }
}

internal impl ShadingFunction
{
    // Reads the function of `node` for a color space of `outputs` components, or an empty one.
    func read(parser: *PdfParser, node: u32, outputs: u64)->ShadingFunction
    {
        var result: #returntype
        if outputs < 1 or outputs > 4 or readFunctionNode(parser, node, outputs, ref result, 0) < 0
        {
            result.nodes.clear()
        }

        return result
    }

    // Tells whether a function was read.
    mtd const isValid()->bool => .nodes.count != 0

    // Writes the components for `input`, clamped to the unit interval.
    mtd const sample(input: f64, channels: u64, output: [..] f64)
    {
        var values: [8] f64
        .nodes[0].evaluate(me, input, values)
        for channel in channels
        {
            output[channel] = Math.saturate(Math.isFinite(values[channel]) ? values[channel] : 0.0)
        }
    }

    // Approximates the function over `[first, last]` by a stitching of linear pieces.
    //
    // The intervals are split where a straight line leaves the function by more than a 256th of
    // the range, so a step becomes a ramp narrower than a pixel and a smooth curve keeps its shape.
    mtd const approximate(channels: u64, first, last: f64)->ShadingStitch
    {
        var result: #returntype
        if not .isValid() or first >= last
        {
            return result
        }

        var work: ShadingApproximation
        work.channels = channels
        var begin: [4] f64
        .sample(first, channels, begin)
        var left = begin
        var edge = first
        for index in ApproximateSplits
        {
            let upper = first + (last - first) * cast(f64, index + 1) / cast(f64, ApproximateSplits)
            var end: [4] f64
            .sample(upper, channels, end)
            work.divide(me, edge, upper, left, end, 0)
            left = end
            edge = upper
        }

        result.domain = [first, last]
        var previous = begin
        for index in work.bounds.count
        {
            var piece: LinearShadingFunction
            piece.domain   = [0.0, 1.0]
            piece.channels = channels
            piece.range    = [0.0, 1.0, 0.0, 1.0, 0.0, 1.0, 0.0, 1.0]
            for channel in channels
            {
                piece.start[channel]   = previous[channel]
                piece.last[channel]    = work.values[index][channel]
                piece.slope[channel]   = piece.last[channel] - piece.start[channel]
                piece.minimum[channel] = 0
                piece.maximum[channel] = 1
            }

            previous = work.values[index]
            result.pieces.add(piece)
            if index + 1 < work.bounds.count
            {
                result.bounds.add(work.bounds[index])
            }

            result.encode.add(0.0)
            result.encode.add(1.0)
        }

        return result
    }
}
