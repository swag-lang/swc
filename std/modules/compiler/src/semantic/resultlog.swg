#global internal
#global namespace Semantic

using Core

// Records what reading the result of an evaluation adds to the data of the program, so that another program can add the
// same in the same order.
struct ResultLog
{
    steps: Array!{ResultStep}
    bytes: Array!{u8}     // Texts, then what the pieces of data hold

    private pieces: Array!{ResultPiece}
}

// Adds one thing to the data. The pieces are numbered in order, texts too.
struct ResultStep
{
    kind:   ResultStepKind
    part:   u32     // Alignment of a piece that is a variable plus one, or zero; or piece where an address is
    count:  u64     // Bytes of a piece, or place of an address there
    target: u64     // Piece, value or function that an address leads to
    delta:  u64     // Byte there
}

enum ResultStepKind: u32
{
    Data           // Adds a piece of data
    Constant       // Adds one that the program never changes
    Text           // Adds a text
    ToPiece        // Writes the address of a piece
    ToValue        // Writes the address of a value that the evaluation could read
    ToFunction     // Writes the address of a function
    ToStart        // Writes the address of the start of the data, which an empty text has
}

private struct ResultPiece
{
    offset: u64     // Place in the data
    size:   u64
    isText: bool
}

impl ResultLog
{
    // Notes that the data has a new piece at `offset`.
    mtd addData(offset, size, align: u64, isVariable: bool)
    {
        .steps.add(ResultStep{isVariable ? .Data : .Constant, cast(u32, align), size})
        .pieces.add(ResultPiece{offset, size})
    }

    // Notes that a text was asked for, and is at `offset`.
    mtd addText(offset: u64, text: string)
    {
        if text.count != 0
        {
            .steps.add(ResultStep{.Text, 0, text.count})
            .pieces.add(ResultPiece{offset, text.count, true})
            .bytes.add(cast([..] const u8, text))
        }
    }

    // Notes that the address of the byte `target`, or of a function, is written at `offset`. Neither means anything in
    // another program before [[close]].
    mtd addAddress(offset, target: u64, isFunction: bool)
    {
        let place = .pieceAt(offset)
        .steps.add(ResultStep{isFunction ? .ToFunction : .ToValue, place, offset - .pieces[place].offset, target})
    }

    // Names what the addresses lead to by their order in `walk`, and adds what the pieces hold. Returns false when an
    // address leads to something that the walk did not meet.
    mtd close(walk: *const EvaluationWalk)->bool
    {
        // Looking for a piece goes through all of them.
        const PieceLimit = 4096_u64
        if .pieces.count > PieceLimit
        {
            return false
        }

        let program = walk.program
        for ref step in .steps
        {
            if step.kind == .ToFunction
            {
                let order = walk.findFunction(cast(u32, step.target))
                if order == NoValue
                {
                    return false
                }

                step.target = order
            }
            else if step.kind == .ToValue
            {
                let offset = step.target
                let piece  = .pieceAt(offset)
                if piece != NoValue
                {
                    step.kind   = .ToPiece
                    step.target = piece
                    step.delta  = offset - .pieces[piece].offset
                }
                else if offset == 0
                {
                    step.kind = .ToStart
                }
                else
                {
                    let index = program.dataMap.indexOf(offset)
                    let order = walk.findValue(index)
                    if order == NoValue
                    {
                        return false
                    }

                    step.target = order
                    step.delta  = offset - program.dataMap.starts[index]
                }
            }
        }

        for ref piece in .pieces where not piece.isText
        {
            .bytes.add(program.module.data.toSlice()[piece.offset until piece.offset + piece.size])
        }

        return true
    }

    // Returns the place of the first piece.
    mtd const placeOfResult()->u64 => .pieces[0].offset

    // Adds to the program what a closed log holds. Returns false, with nothing added, when the log is wrong.
    mtd addTo(walk: *const EvaluationWalk)->bool
    {
        if not .isRight(walk)
        {
            return false
        }

        let program = walk.program
        var at      = 0_u64
        .pieces.clear()
        for ref step in .steps
        {
            switch step.kind
            {
            case .Data, .Constant:
                .pieces.add(ResultPiece{program.addData(step.count, step.part, isVariable: step.kind == .Data), step.count})

            case .Text:
                let text = Swag.makeString(.bytes.storage() + at, step.count)
                .pieces.add(ResultPiece{program.addText(text), step.count, true})
                at += step.count

            case .ToPiece:
                program.relocate(.placeOf(step), .pieces[step.target].offset + step.delta)

            case .ToValue:
                program.relocate(.placeOf(step), program.dataMap.starts[walk.values[step.target]] + step.delta)

            case .ToFunction:
                program.relocate(.placeOf(step), walk.functions[step.target], true)

            case .ToStart:
                program.relocate(.placeOf(step), 0)
            }
        }

        for ref piece in .pieces where not piece.isText
        {
            Memory.copy(program.module.data.storage() + piece.offset, .bytes.storage() + at, piece.size)
            at += piece.size
        }

        return true
    }
}

private impl ResultLog
{
    // Returns the first piece that holds a byte or ends there, or `NoValue`. A text can be in several ones.
    mtd const pieceAt(offset: u64)->u32
    {
        for i in .pieces.count where offset - #wrap .pieces[i].offset <= .pieces[i].size
        {
            return cast(u32, i)
        }

        return NoValue
    }

    mtd const placeOf(step: *const ResultStep)->u64 => .pieces[step.part].offset + step.count

    // Tells whether every step only names what is there.
    mtd const isRight(walk: *const EvaluationWalk)->bool
    {
        var sizes: Array!{u64}
        var total = 0_u64
        for ref step in .steps
        {
            if step.kind <= .Text
            {
                if step.count > .bytes.count - total or step.kind != .Text and not Math.isPowerOf2(step.part)
                {
                    return false
                }

                total += step.count
                sizes.add(step.count)
                continue
            }

            if step.part >= sizes.count or sizes[step.part] < 8 or step.count > sizes[step.part] - 8
            {
                return false
            }

            switch step.kind
            {
            case .ToPiece where step.target >= sizes.count or step.delta > sizes[step.target]: return false
            case .ToValue where step.target >= walk.values.count or step.delta >= walk.program.module.variables[walk.values[step.target]].size: return false
            case .ToFunction where step.target >= walk.functions.count or step.target == 0:    return false
            default: break
            }
        }

        return total == .bytes.count and .steps.count != 0 and .steps[0].kind <= .Constant
    }
}
