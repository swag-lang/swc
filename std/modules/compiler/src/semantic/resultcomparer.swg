#global internal
#global namespace Semantic

using Core

// An evaluation that takes an address for a number runs twice, with its memory at two places. What the digits of the address
// changed in its result is different then, while a comparison with null or a remainder by the alignment is not.

// Compares the results of the same evaluation in two interpreters.
struct ResultComparer
{
    program: *const Program
    first:   *Interpreter
    second:  *Interpreter
    memory:  *const CompilerMemory     // What `first` allocated
    other:   *const CompilerMemory     // What `second` allocated
    done:    HashSet!{u64}             // Addresses of `first` that were followed
}

impl ResultComparer
{
    // Returns whether the values of type `type` at the addresses `a` and `b` mean the same.
    mtd isSame(type: TypeId, a, b: u64)->bool
    {
        let types  = ref .program.types
        let record = deref types.get(type)
        switch types.storageKind(type)
        {
        case .Array:
            return .areSame(record.element, a, b, record.count)

        case .Struct, .Record:
            let layout  = deref types.structOf(type)
            let isUnion = record.flags & .Union != .Zero
            for i in layout.fieldCount
            {
                // Nothing tells which field of a union has its value, and the bytes after that one have no meaning.
                let field = deref ref types.fields[layout.firstField + i]
                if .isSame(field.type, a + field.offset, b + field.offset) == isUnion
                {
                    return isUnion
                }
            }

            return not isUnion or layout.fieldCount == 0

        case .String, .Slice:
            let count   = .word(a + 8)
            let element = types.kindOf(type) == .Slice ? record.element : Native.U8
            return count == .word(b + 8) and .leadToSame(element, .word(a), .word(b), count)

        case .Pointer, .BlockPointer:
            return .leadToSame(record.element, .word(a), .word(b), 1)

        case .Any, .Interface:
            return .isSamePlace(.word(a), .word(b)) and .isSamePlace(.word(a + 8), .word(b + 8))

        case .Function, .CString, .Closure:
            return .isSamePlace(.word(a), .word(b))

        default:
            return Memory.compare(cast([*] const u8, a), cast([*] const u8, b), types.sizeOf(type)) == 0
        }
    }

    // Returns whether the words at `places`, addresses of `first`, are the same in both evaluations.
    //
    // `dataSize` is the size of the data of each one.
    mtd haveSameNumbers(places: [..] const u64, dataSize: u64)->bool
    {
        for place in places
        {
            let twin = .twinOf(place, dataSize)
            if twin == 0 or .word(place) != .word(twin)
            {
                return false
            }
        }

        return true
    }

    // Returns the address in `second` of what is at `address` in `first`, or zero.
    private mtd twinOf(address, dataSize: u64)->u64
    {
        let offset = address - #wrap cast(u64, .first.dataAddress())
        if offset < dataSize
        {
            .second.touch(offset, #sizeof(u64))
            return cast(u64, .second.dataAddress(offset))
        }

        for block, i in .memory.blocks
        {
            let inside = address - #wrap cast(u64, block.buffer)
            if inside < block.count
            {
                return i < .other.blocks.count and .other.blocks[i].count == block.count ? cast(u64, .other.blocks[i].buffer) + inside : 0
            }
        }

        return 0
    }

    // Compares `count` values side by side.
    private mtd areSame(element: TypeId, a, b, count: u64)->bool
    {
        let size = .program.types.sizeOf(element)
        for i in count
        {
            if not .isSame(element, a + i * size, b + i * size)
            {
                return false
            }
        }

        return true
    }

    // Compares two addresses, then the values there when the evaluation allocated them.
    private mtd leadToSame(element: TypeId, a, b, count: u64)->bool
    {
        if not .isSamePlace(a, b)
        {
            return false
        }

        let block  = allocationOf(.memory, a)
        let offset = a - #wrap cast(u64, block.buffer)
        let size   = .program.types.sizeOf(element)
        if size == 0 or
           offset >= block.count or
           count > (block.count - offset) / size or
           .done.contains(a)
        {
            return true
        }

        .done.add(a)
        return .areSame(element, a, b, count)
    }

    // Returns whether two addresses are at the same place of the memory of each evaluation.
    private mtd const isSamePlace(a, b: u64)->bool
    {
        let block = allocationOf(.memory, a)
        if block.count != 0
        {
            let twin = allocationOf(.other, b)
            return block.count == twin.count and a - #wrap cast(u64, block.buffer) == b - #wrap cast(u64, twin.buffer)
        }

        return a == b or a - #wrap cast(u64, .first.dataAddress()) == b - #wrap cast(u64, .second.dataAddress())
    }

    private mtd const word(address: u64)->u64 => deref cast(*const u64, address)
}

// Returns whether a value of a union holds an address that another field can show as a number.
func showsAddress(program: *const Program, type: TypeId)->bool
{
    let types  = ref program.types
    let record = types.get(type)
    let kind   = types.storageKind(type)
    if kind == .Array
    {
        return showsAddress(program, record.element)
    }

    if kind != .Struct and kind != .Record
    {
        return TypeTable.isAddress(kind) or TypeTable.isPair(kind) or kind == .Closure
    }

    let layout = deref types.structOf(type)
    for i in layout.fieldCount
    {
        if showsAddress(program, types.fields[layout.firstField + i].type)
        {
            return true
        }
    }

    return false
}
