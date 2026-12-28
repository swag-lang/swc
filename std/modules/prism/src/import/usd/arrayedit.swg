#global namespace Usd

using Core

// The instructions of an array edit. The numbers are those of the crate format.
private enum ArrayEditOp: u8
{
    Write         = 0     // The literal to write, the index.
    WriteElement  = 1     // The index of the element to copy, the index to copy it to.
    Insert        = 2     // The literal, the index it takes.
    InsertElement = 3
    Erase         = 4     // The index.
    Grow          = 5     // The least number of elements.
    GrowFilled    = 6     // The least number of elements, the literal of the new ones.
    Resize        = 7
    ResizeFilled  = 8
    Shrink        = 9     // The greatest number of elements.
}

// The index of an insertion at the end of the array.
private const EndIndex = Swag.S64.Min

// An operation in the instructions is a number of repetitions, below its code.
private const OperationShift = 56_u64
private const RepeatMask     = (1_u64 << OperationShift) - 1

// Elements that the insertions and removals of one edit can move. Each of them moves what follows.
private const MaxMovedElements = 1_u64 << 31

// Where an element of the edited array comes from: an element of the base, a literal of the edit,
// or nothing, which makes a zero.
private const LiteralBit = 1_u64 << 63
private const ZeroSource = Swag.U64.Max

// Reports whether `value` edits the array of the weaker opinions instead of replacing it: a decoded
// edit, or the source that the text reader keeps.
func isArrayEdit(value: Value)->bool
{
    return value.isEdit or (value.type == .Unregistered and Utf8.startsWith(value.text(), "edit"))
}

private func operandCount(op: ArrayEditOp)->u64
{
    switch op
    {
    case .Erase, .Grow, .Resize, .Shrink: return 1
    default: return 2
    }
}

private func operationOf(word: s64)->ArrayEditOp fail
{
    var code = cast(u8, cast #wrap(u64, word) >> OperationShift)
    if code > cast(u8, ArrayEditOp.Shrink)
    {
        fail invalidError("USD array edit has the unknown operation %", code)
    }

    return deref cast(*const ArrayEditOp, ref code)
}

// Reads the source of an edit of an array of `typeName`, as in `edit [write 7 to [0]; append 8]`.
func parseArrayEdit(source, typeName: string, limits: ReadLimits)->Value fail
{
    let type = valueTypeOf(typeName)
    if type.type == .Invalid or not type.isArray
    {
        fail unsupportedError("USD array edit of the type % is not supported", typeName)
    }

    func readNumber(scanner: *TextScanner)->s64 fail
    {
        let number = try readValue(scanner, .Int64, false)
        return cast([*] const s64, number.bytes.toSlice().buffer)[0]
    }

    func readIndex(scanner: *TextScanner)->s64 fail
    {
        try scanner.require('[', "the index of an array edit")
        let index = try readNumber(scanner)
        try scanner.require(']', "the index of an array edit")
        return index
    }

    // Adds the operand of an operation, a literal or the index of an element, and tells which.
    func readOperand(scanner: *TextScanner, literals: *Value, words: *Array!{s64})->bool fail
    {
        if (try scanner.peek()) == '['
        {
            words.add(try readIndex(scanner))
            return false
        }

        let literal = try readValue(scanner, literals.type, false)
        words.add(cast(s64, literals.count()))
        literals.bytes.add(literal.bytes.toSlice())
        literals.strings.add(literal.strings.toSlice())
        return true
    }

    var scanner = TextScanner{text: source, remainingBytes: limits.maxValueBytes, maxDepth: limits.maxDepth}
    var words:  Array!{s64}
    var result: #returntype
    result.type    = type.type
    result.isArray = true
    result.isEdit  = true
    discard try scanner.acceptWord("edit")
    try scanner.require('[', "an array edit")
    while not try scanner.accept(']')
    {
        if try scanner.accept(';')
        {
            continue
        }

        // The operation comes before its operands, which say what it exactly is.
        let word = try scanner.readName("an array edit")
        let head = words.count
        var op   = ArrayEditOp.Write
        words.add(0)
        switch word
        {
        case "write":
            op = try readOperand(ref scanner, ref result, ref words) ? ArrayEditOp.Write : ArrayEditOp.WriteElement
            if not try scanner.acceptWord("to")
            {
                fail scanner.error("an array edit writes to no index")
            }

            words.add(try readIndex(ref scanner))

        case "insert", "prepend", "append":
            op = try readOperand(ref scanner, ref result, ref words) ? ArrayEditOp.Insert : ArrayEditOp.InsertElement
            if word != "insert"
            {
                words.add(word == "append" ? EndIndex : 0_s64)
            }
            else if try scanner.acceptWord("at")
            {
                words.add(try readIndex(ref scanner))
            }
            else
            {
                fail scanner.error("an array edit inserts at no index")
            }

        case "erase":
            op = .Erase
            words.add(try readIndex(ref scanner))

        case "minsize", "resize":
            let isResize = word == "resize"
            words.add(try readNumber(ref scanner))
            if not try scanner.acceptWord("fill")
            {
                op = isResize ? ArrayEditOp.Resize : ArrayEditOp.Grow
            }
            else
            {
                op = isResize ? ArrayEditOp.ResizeFilled : ArrayEditOp.GrowFilled
                if not try readOperand(ref scanner, ref result, ref words)
                {
                    fail scanner.error("an array edit fills with an element")
                }
            }

        case "maxsize":
            op = .Shrink
            words.add(try readNumber(ref scanner))

        default:
            fail scanner.error("an array edit has the unknown operation \"%\"", word)
        }

        words[head] = cast #wrap(s64, (cast(u64, cast(u8, op)) << OperationShift) | 1)
    }

    result.entries.add(DictionaryEntry{value: Value.ofElements!{s64}(.Int64, words.toSlice(), true)})
    return result
}

// Applies the decoded `edit` to `base`, whose elements it takes only when they have its type. An
// index that is not in the array makes its operation do nothing, as in OpenUSD.
func applyArrayEdit(edit, base: Value, limits: ReadLimits)->Value fail
{
    let layout      = elementLayout(edit.type)
    let stride      = cast(u64, layout.count) * componentSize(layout.kind)
    let hasBase     = base.type == edit.type and base.isArray and not base.isEdit
    let maxElements = limits.maxValueBytes / Math.max(stride, #sizeof(u64))
    let literals    = edit.count()

    // Returns the place of the element `index`, which counts from the end when it is negative, or
    // `count` when there is none.
    func placeOf(index: s64, count: u64)->u64
    {
        let place = index < 0 ? index + cast(s64, count) : index
        return place >= 0 and cast(u64, place) < count ? cast(u64, place) : count
    }

    var items: Array!{u64}
    var moved = 0_u64
    items.resize(hasBase ? base.count() : 0_u64)
    for ref item, index in items
    {
        deref item = index
    }

    let source = edit.entries.isEmpty() ? Value{} : edit.entries[0].value
    let words  = Swag.makeSlice(cast([*] const s64, source.bytes.toSlice().buffer), source.bytes.count / 8)
    var at     = 0_u64
    while at < words.count
    {
        let op       = try operationOf(words[at])
        let operands = operandCount(op)
        let repeats  = cast #wrap(u64, words[at]) & RepeatMask
        at += 1
        if repeats > (words.count - at) / operands
        {
            fail invalidError("USD array edit ends before its operands")
        }

        for _ in repeats
        {
            let first  = words[at]
            let second = operands == 2 ? words[at + 1] : 0_s64
            at += operands

            // What the operation writes.
            var item = ZeroSource
            switch op
            {
            case .Write, .Insert, .GrowFilled, .ResizeFilled:
                let literal = op == .Write or op == .Insert ? first : second
                if literal < 0 or cast(u64, literal) >= literals
                {
                    fail invalidError("USD array edit has no value %", literal)
                }

                item = LiteralBit | cast(u64, literal)

            case .WriteElement, .InsertElement:
                let place = placeOf(first, items.count)
                if place == items.count
                {
                    continue
                }

                item = items[place]

            default:
                break
            }

            switch op
            {
            case .Write, .WriteElement:
                let place = placeOf(second, items.count)
                if place < items.count
                {
                    items[place] = item
                }

            case .Insert, .InsertElement:
                if items.count >= maxElements
                {
                    fail limitError("USD array edit makes more than % elements", maxElements)
                }

                // An array of n elements has n + 1 places to insert at, counted from n.
                let place = second < 0 and second != EndIndex ? second + cast(s64, items.count) : second
                if second == EndIndex or place == cast(s64, items.count)
                {
                    items.add(item)
                }
                else if place >= 0 and place < cast(s64, items.count)
                {
                    moved += items.count - cast(u64, place)
                    items.insertAt(cast(u64, place), item)
                }

            case .Erase:
                let place = placeOf(first, items.count)
                if place < items.count
                {
                    moved += items.count - place
                    items.removeAtOrdered(place)
                }

            default:
                if first < 0
                {
                    continue
                }

                let size = cast(u64, first)
                if op == .Shrink or op == .Resize or op == .ResizeFilled
                {
                    items.resize(Math.min(size, items.count))
                }

                if op != .Shrink and size > items.count
                {
                    if size > maxElements
                    {
                        fail limitError("USD array edit makes more than % elements", maxElements)
                    }

                    let known = items.count
                    items.resize(size)
                    for index in known until size
                    {
                        items[index] = item
                    }

                    moved += size - known
                }
            }

            if moved > MaxMovedElements
            {
                fail limitError("USD array edit moves more than % elements", MaxMovedElements)
            }
        }
    }

    var result: #returntype
    result.type    = edit.type
    result.isArray = true
    if not stride
    {
        result.strings.resize(items.count)
        for item, index in items where item != ZeroSource
        {
            let isLiteral = (item & LiteralBit) != 0
            result.strings[index] = isLiteral ? edit.strings[item & ~LiteralBit] : base.strings[item]
        }

        return result
    }

    result.bytes.resize(items.count * stride)
    for item, index in items where item != ZeroSource
    {
        let isLiteral = (item & LiteralBit) != 0
        let origin    = isLiteral ? edit.bytes.toSlice().buffer : base.bytes.toSlice().buffer
        Memory.copy(result.bytes.storage() + index * stride, origin + (item & ~LiteralBit) * stride, stride)
    }

    return result
}
