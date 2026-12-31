#global internal

using Core

// Shows the marks of a function that is written, for the analysis: [[Compiler.StoredMarks]] holds the lists.
struct KeptMarks
{
    ranges:         [..] const CheckRange    = []     // In the order of the instructions; everything is checked before the first one
    values:         [..] const ValueMark     = []     // In the order of the instructions
    moves:          [..] const MoveMark      = []     // In the order of the instructions
    views:          [..] const ViewMark      = []
    places:         [..] const PlaceMark     = []     // In the order of the declarations; the last one of an address is the good one
    owned:          [..] const OwnedMark     = []
    leaves:         [..] const LeaveMark     = []     // In the order of the instructions
    contexts:       [..] const ContextMark   = []
    elements:       [..] const ElementMark   = []     // In the order of the values
    takes:          [..] const TakeMark      = []
    renewals:       [..] const u32           = []     // Calls that put right a value just copied or moved, by index
    ends:           [..] const u32           = []     // Calls that run what a value does at its end, by index
    requests:       [..] const RequestMark   = []     // In the order of the instructions
    fields:         [..] const FieldMark     = []     // In the order of the instructions, for a strict source only
    methods:        [..] const MethodMark    = []     // The same
    conditions:     [..] const ConditionMark = []     // The same
    unasked:        [..] const u32           = []     // Tests that only the proof asks for, by the index of their branch or trap
    syncMoves:      [..] const SyncMoveMark  = []     // The same
    raws:           [..] const RawMark       = []     // Operations that nothing proves, in the order of the source, for a strict source only
    digits:         [..] const u32           = []     // Instructions that follow an address read as a number, by index, for a strict source only
    allocators:     [..] const AllocatorMark = []     // The same
    failures:       [..] const u32           = []     // Returns of a call that failed, whose result nobody reads, by index
    counts:         [..] const IrValue       = []     // Words that are numbers for the program, and never addresses
    numbers:        [..] const u32           = []     // Stores in the place of a number, by index: nobody reads an address there
    expansions:     [..] const ExpansionMark = []     // In the order of the instructions
    scopes:         [..] const u32           = []     // Scope around each one, which comes before it
    strict:         [..] const StrictMark    = []
    encoded:        [..] const IrValue       = []     // Addresses that the code turns into numbers
    errorValue:     IrValue                           // Parameter that shows where an error goes, or `NoValue`
    changes:        Semantic.KeptChanges              // What the source changes while views can show it
    keepsViews:     bool                              // What the function returns is copied before its variables end
    returnsAddress: bool                              // The result of the function is a pointer
}

// Holds the marks of a function that is written.
//
// Nearly every function lacks most of the lists, and all stay until the end: those that have something are in one block,
// one after the other, and a bit tells which ones they are.
struct StoredMarks
{
    storage:        Array!{u8}     // Each list, after the number of its items
    lists:          u32            // One bit for each list that is there, in the order of the storage
    errorValue:     IrValue        // The same as in [[Compiler.KeptMarks]]
    keepsViews:     bool
    returnsAddress: bool
    isAnalyzed:     bool
}

// Writes the lists of a function, one after the other.
private struct MarkWriter
{
    storage: *Array!{u8}
    lists:   u32     // Those that are written
    next:    u32     // Bit of the next one
}

// Reads them, in the same order.
private struct MarkReader
{
    at:    [*] const u8     // The next one that is there
    lists: u32     // Those that are left, the next one in the lowest bit
}

impl MarkWriter
{
    // Writes a list, or only that there is none.
    mtd add!{T}(list: *const Array!{T})
    {
        let bit = 1_u32 << .next
        .next += 1
        if list.isEmpty()
        {
            return
        }

        let count  = list.count
        let size   = Memory.align(count * #sizeof(T), 8)
        let target = .storage.emplaceAddress(cast(u32, size + 8))
        Memory.copy(target, cast([*] const u8, ref count), 8)
        Memory.copy(target + 8, list.storage(), count * #sizeof(T))
        .lists |= bit
    }
}

impl MarkReader
{
    // Shows the next list in `list`, which has nothing yet.
    mtd read!{T}(list: *[..] const T)
    {
        let isThere = .lists & 1 != 0
        .lists >>= 1
        if not isThere
        {
            return
        }

        let count = deref cast(*const u64, .at)
        deref list = Swag.makeSlice(cast([*] const T, .at + 8), count)
        .at        += 8 + Memory.align(count * #sizeof(T), 8)
    }
}

impl StoredMarks
{
    // Copies the marks that the code generator wrote. `buffer` is only a place to prepare them.
    func from(marks: *const FunctionMarks, buffer: *Array!{u8})->StoredMarks
    {
        var result = StoredMarks{errorValue: marks.errorValue, keepsViews: marks.keepsViews, returnsAddress: marks.returnsAddress, isAnalyzed: marks.isAnalyzed}
        var writer = MarkWriter{storage: buffer}
        buffer.clear()
        writer.add(ref marks.ranges)
        writer.add(ref marks.values)
        writer.add(ref marks.moves)
        writer.add(ref marks.views)
        writer.add(ref marks.places)
        writer.add(ref marks.owned)
        writer.add(ref marks.leaves)
        writer.add(ref marks.contexts)
        writer.add(ref marks.elements)
        writer.add(ref marks.takes)
        writer.add(ref marks.renewals)
        writer.add(ref marks.ends)
        writer.add(ref marks.requests)
        writer.add(ref marks.fields)
        writer.add(ref marks.methods)
        writer.add(ref marks.conditions)
        writer.add(ref marks.unasked)
        writer.add(ref marks.syncMoves)
        writer.add(ref marks.raws)
        writer.add(ref marks.digits)
        writer.add(ref marks.allocators)
        writer.add(ref marks.failures)
        writer.add(ref marks.counts)
        writer.add(ref marks.numbers)
        writer.add(ref marks.expansions)
        writer.add(ref marks.scopes)
        writer.add(ref marks.strict)
        writer.add(ref marks.encoded)
        writer.add(ref marks.changes.changes)
        writer.add(ref marks.changes.visits)
        writer.add(ref marks.changes.turns)
        result.lists = writer.lists
        if not buffer.isEmpty()
        {
            result.storage.reserve(buffer.count)
            result.storage.add(buffer.toSlice())
        }

        return result
    }

    // Shows the marks, as long as nothing replaces them.
    mtd const open()->KeptMarks
        where result keeps me
    {
        var result = KeptMarks{errorValue: .errorValue, keepsViews: .keepsViews, returnsAddress: .returnsAddress}
        if .lists == 0
        {
            return result
        }

        var reader = MarkReader{.storage.storage(), .lists}
        reader.read(ref result.ranges)
        reader.read(ref result.values)
        reader.read(ref result.moves)
        reader.read(ref result.views)
        reader.read(ref result.places)
        reader.read(ref result.owned)
        reader.read(ref result.leaves)
        reader.read(ref result.contexts)
        reader.read(ref result.elements)
        reader.read(ref result.takes)
        reader.read(ref result.renewals)
        reader.read(ref result.ends)
        reader.read(ref result.requests)
        reader.read(ref result.fields)
        reader.read(ref result.methods)
        reader.read(ref result.conditions)
        reader.read(ref result.unasked)
        reader.read(ref result.syncMoves)
        reader.read(ref result.raws)
        reader.read(ref result.digits)
        reader.read(ref result.allocators)
        reader.read(ref result.failures)
        reader.read(ref result.counts)
        reader.read(ref result.numbers)
        reader.read(ref result.expansions)
        reader.read(ref result.scopes)
        reader.read(ref result.strict)
        reader.read(ref result.encoded)
        reader.read(ref result.changes.changes)
        reader.read(ref result.changes.visits)
        reader.read(ref result.changes.turns)
        return result
    }
}

impl KeptMarks
{
    // Returns the macro that the code of an instruction comes from, or zero.
    mtd const expansionAt(index: u32)->u32
    {
        var result = 0_u32
        for ref mark in .expansions where mark.at <= index
        {
            result = mark.number
        }

        return result
    }

    // Returns the checks that the program asks for at instruction `index`, and the levels of its warnings.
    mtd const checksAt(index: u32)->CheckRange
    {
        var result = CheckRange{checks: .All}
        for ref range in .ranges
        {
            if range.at > index
            {
                break
            }

            result = range
        }

        return result
    }

    // Returns what the call at instruction `index` asks an allocator for.
    mtd const requestAt(index: u32)->maybe *const RequestMark
    {
        for ref mark in .requests where mark.at == index
        {
            return mark
        }

        return null
    }

    // Returns whether the call at instruction `index` runs what a value does at its end.
    mtd const isEnd(index: u32)->bool
    {
        for at in .ends where at == index
        {
            return true
        }

        return false
    }

    // Returns how far the element that a value shows can be from the first one of its array, plus one, or zero when
    // nothing tells it. `deferredOffset`, when given, must be the one recorded for the array, and `accessSize` must fit in one element.
    mtd const roomOf(value: IrValue, needsBounds = false, deferredOffset = Swag.U64.Max, accessSize = 0_u64)->u32
    {
        let low = countFirst(.elements, it.value < value)

        return low < .elements.count and
               .elements[low].value == value and
               (deferredOffset == Swag.U64.Max or .elements[low].deferredOffset == deferredOffset) and
               accessSize <= .elements[low].elementBytes and
               (not needsBounds or .elements[low].bounded) ? .elements[low].room : 0
    }
}
