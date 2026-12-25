#global internal

using Core

// Holds the marks of a function that is written, for the analysis.
//
// Nearly every function lacks most of them, and all stay until the end: they are in one block without room for more.
#[Swag.NoCopy]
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
    isAnalyzed:     bool                              // The function was judged, and nothing is left to report

    private storage: Array!{u8}     // Every list
}

impl KeptMarks
{
    // Copies the marks that the code generator wrote.
    func from(marks: *const FunctionMarks)->KeptMarks
    {
        var result = KeptMarks{errorValue: marks.errorValue, keepsViews: marks.keepsViews, returnsAddress: marks.returnsAddress, isAnalyzed: marks.isAnalyzed}
        var size   = 0_u64
        size += sizeOf(ref marks.ranges)
        size += sizeOf(ref marks.values)
        size += sizeOf(ref marks.moves)
        size += sizeOf(ref marks.views)
        size += sizeOf(ref marks.places)
        size += sizeOf(ref marks.owned)
        size += sizeOf(ref marks.leaves)
        size += sizeOf(ref marks.contexts)
        size += sizeOf(ref marks.elements)
        size += sizeOf(ref marks.takes)
        size += sizeOf(ref marks.renewals)
        size += sizeOf(ref marks.ends)
        size += sizeOf(ref marks.requests)
        size += sizeOf(ref marks.fields)
        size += sizeOf(ref marks.methods)
        size += sizeOf(ref marks.conditions)
        size += sizeOf(ref marks.raws)
        size += sizeOf(ref marks.digits)
        size += sizeOf(ref marks.allocators)
        size += sizeOf(ref marks.failures)
        size += sizeOf(ref marks.counts)
        size += sizeOf(ref marks.numbers)
        size += sizeOf(ref marks.expansions)
        size += sizeOf(ref marks.scopes)
        size += sizeOf(ref marks.strict)
        size += sizeOf(ref marks.encoded)
        size += sizeOf(ref marks.changes.changes)
        size += sizeOf(ref marks.changes.visits)
        size += sizeOf(ref marks.changes.turns)
        if size == 0
        {
            return result
        }

        result.storage.reserve(size)
        result.ranges          = result.copy(ref marks.ranges)
        result.values          = result.copy(ref marks.values)
        result.moves           = result.copy(ref marks.moves)
        result.views           = result.copy(ref marks.views)
        result.places          = result.copy(ref marks.places)
        result.owned           = result.copy(ref marks.owned)
        result.leaves          = result.copy(ref marks.leaves)
        result.contexts        = result.copy(ref marks.contexts)
        result.elements        = result.copy(ref marks.elements)
        result.takes           = result.copy(ref marks.takes)
        result.renewals        = result.copy(ref marks.renewals)
        result.ends            = result.copy(ref marks.ends)
        result.requests        = result.copy(ref marks.requests)
        result.fields          = result.copy(ref marks.fields)
        result.methods         = result.copy(ref marks.methods)
        result.conditions      = result.copy(ref marks.conditions)
        result.raws            = result.copy(ref marks.raws)
        result.digits          = result.copy(ref marks.digits)
        result.allocators      = result.copy(ref marks.allocators)
        result.failures        = result.copy(ref marks.failures)
        result.counts          = result.copy(ref marks.counts)
        result.numbers         = result.copy(ref marks.numbers)
        result.expansions      = result.copy(ref marks.expansions)
        result.scopes          = result.copy(ref marks.scopes)
        result.strict          = result.copy(ref marks.strict)
        result.encoded         = result.copy(ref marks.encoded)
        result.changes.changes = result.copy(ref marks.changes.changes)
        result.changes.visits  = result.copy(ref marks.changes.visits)
        result.changes.turns   = result.copy(ref marks.changes.turns)
        return result
    }

    private func sizeOf!{T}(list: *const Array!{T})->u64 => Memory.align(list.count * #sizeof(T), 8)

    // Adds a list to the storage, which has room for it.
    private mtd copy!{T}(list: *const Array!{T})->[..] const T
    {
        if list.isEmpty()
        {
            return []
        }

        let first = .storage.count
        .storage.count += sizeOf(list)
        let target = .storage.storage() + first
        Memory.copy(target, list.storage(), list.count * #sizeof(T))
        return Swag.makeSlice(cast([*] const T, target), list.count)
    }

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
    // nothing tells it.
    mtd const roomOf(value: IrValue)->u32
    {
        var low, high = 0_u64
        high = .elements.count
        while low < high
        {
            let middle = (low + high) / 2
            if .elements[middle].value < value
            {
                low = middle + 1
            }
            else
            {
                high = middle
            }
        }

        return low < .elements.count and .elements[low].value == value ? .elements[low].room : 0
    }
}
