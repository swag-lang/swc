#global internal
#global namespace Dwarf

using Core

// Numbers the shapes of the records that describe types and variables, after the three ones without them.
private enum Record: u8
{
    Function = 4     // One that returns a value
    Procedure        // One that returns nothing
    Base
    Pointer
    AnyPointer
    Array
    Bounds
    Structure
    Union
    Unknown     // Bytes that nothing describes
    Member
    Enumeration
    SignedValue
    UnsignedValue
    Code
    CodeWithoutResult
    Argument
    Parameter
    Variable
    Block
    ScatteredBlock
    Global
}

// Describes how to read the records of types and variables.
func addVariableShapes(bytes: *Array!{u8})
{
    func record(bytes: *Array!{u8}, code: Record, tag: u8, hasChildren: bool, shape: [..] const Shape)
    {
        addShape(bytes, cast(u8, code), tag, hasChildren, shape)
    }

    record(bytes, .Function, 0x2E, true, [
        Shape{.Name, .Text},
        Shape{.LowPc, .Address},
        Shape{.HighPc, .Data4},
        Shape{.File, .Unsigned},
        Shape{.Line, .Unsigned},
        Shape{.Prototyped, .Present},
        Shape{.FrameBase, .Expression},
        Shape{.Type, .Reference}])
    record(bytes, .Procedure, 0x2E, true, [
        Shape{.Name, .Text},
        Shape{.LowPc, .Address},
        Shape{.HighPc, .Data4},
        Shape{.File, .Unsigned},
        Shape{.Line, .Unsigned},
        Shape{.Prototyped, .Present},
        Shape{.FrameBase, .Expression}])
    record(bytes, .Base, 0x24, false, [
        Shape{.Name, .Text},
        Shape{.Encoding, .Data1},
        Shape{.Size, .Unsigned}])
    record(bytes, .Pointer, 0x0F, false, [Shape{.Size, .Data1}, Shape{.Type, .Reference}])
    record(bytes, .AnyPointer, 0x0F, false, [Shape{.Size, .Data1}])
    record(bytes, .Array, 0x01, true, [Shape{.Type, .Reference}])
    record(bytes, .Bounds, 0x21, false, [Shape{.Count, .Unsigned}])
    record(bytes, .Structure, 0x13, true, [Shape{.Name, .Text}, Shape{.Size, .Unsigned}])
    record(bytes, .Union, 0x17, true, [Shape{.Name, .Text}, Shape{.Size, .Unsigned}])
    record(bytes, .Unknown, 0x13, false, [Shape{.Name, .Text}, Shape{.Size, .Unsigned}])
    record(bytes, .Member, 0x0D, false, [
        Shape{.Name, .Text},
        Shape{.Type, .Reference},
        Shape{.Place, .Unsigned}])
    record(bytes, .Enumeration, 0x04, true, [
        Shape{.Name, .Text},
        Shape{.Size, .Unsigned},
        Shape{.Type, .Reference}])
    record(bytes, .SignedValue, 0x28, false, [Shape{.Name, .Text}, Shape{.Value, .Signed}])
    record(bytes, .UnsignedValue, 0x28, false, [Shape{.Name, .Text}, Shape{.Value, .Unsigned}])
    record(bytes, .Code, 0x15, true, [Shape{.Prototyped, .Present}, Shape{.Type, .Reference}])
    record(bytes, .CodeWithoutResult, 0x15, true, [Shape{.Prototyped, .Present}])
    record(bytes, .Argument, 0x05, false, [Shape{.Type, .Reference}])
    for it in [Record.Parameter, .Variable]
    {
        record(bytes, it, it == .Parameter ? 0x05 : 0x34, false, [
            Shape{.Name, .Text},
            Shape{.File, .Unsigned},
            Shape{.Line, .Unsigned},
            Shape{.Type, .Reference},
            Shape{.Location, .Expression}])
    }

    record(bytes, .Block, 0x0B, true, [Shape{.LowPc, .Address}, Shape{.HighPc, .Data4}])
    record(bytes, .ScatteredBlock, 0x0B, true, [Shape{.Ranges, .SectionOffset}])
    record(bytes, .Global, 0x34, false, [
        Shape{.Name, .Text},
        Shape{.File, .Unsigned},
        Shape{.Line, .Unsigned},
        Shape{.Type, .Reference},
        Shape{.External, .Present},
        Shape{.Location, .Expression}])
}

impl DebugWriter
{
    // Writes the types that the variables need, and the variables of the module.
    mtd writeTypes()
    {
        let shown = ref .program.module.shown
        let bytes = ref .result.info
        .typeAt.resize(shown.types.count)
        for isNeeded, i in Native.neededTypes(.program.module) where isNeeded
        {
            .typeAt[i] = cast(u32, bytes.count)
            .writeType(ref shown.types[i])
        }

        for ref it in shown.globals where it.type != NoValue
        {
            const AddressOp = 0x03_u8
            let place = .places.placeOf(it.position)
            .begin(.Global, it.name.toString())
            addUnsigned(bytes, place.file)
            addUnsigned(bytes, place.line)
            .type(it.type)
            bytes.add(9_u8)
            bytes.add(AddressOp)
            .field(.Data, cast(u32, it.offset))
        }
    }

    // Writes the places of the types, once they are all known.
    mtd settleTypes()
    {
        for ref it in .typeUses
        {
            Math.writeLittleEndian(.result.info.storage() + it.offset, .typeAt[it.addend])
        }
    }

    // Writes the parameters and the variables of a function, whose record is open, then closes it.
    mtd writeVariables(function: u64)
        where ends .result.infoFields
        where ends .typeUses
    {
        let bytes  = ref .result.info
        let scopes = Native.ShownScopes.of(ref .places, function)
        for ref event in scopes.events
        {
            switch event.step
            {
            case .Close:
                bytes.add(0_u8)

            case .Variable:
                .writeVariable(function, event.index)

            case .Open where event.count == 1:
                let range = scopes.ranges[event.index]
                bytes.add(cast(u8, Record.Block))
                .field(.Code, range.start)
                bytes.addLittleEndian(range.size)

            case .Open:

                // The pairs count from the start of the unit, which is the one of the code.
                bytes.add(cast(u8, Record.ScatteredBlock))
                .field(.Ranges, cast(u32, .result.ranges.count))
                for i in event.index until event.index + event.count
                {
                    let range = scopes.ranges[i]
                    .result.ranges.addLittleEndian(cast(u64, range.start))
                    .result.ranges.addLittleEndian(cast(u64, range.start) + range.size)
                }

                .result.ranges.addLittleEndian(0_u64)
                .result.ranges.addLittleEndian(0_u64)
            }
        }

        bytes.add(0_u8)
    }

    // Starts the record of a function whose variables are known.
    mtd beginFunction(function: u64, range: Native.Range, place: Native.Place)
        where ends .result.infoFields
        where ends .typeUses
    {
        const CallFrame = 0x9C_u8

        let bytes = ref .result.info
        let code  = ref .program.module.functions[function]
        .begin(code.shownResult == NoValue ? .Procedure : .Function, code.name.toString())
        .field(.Code, range.start)
        bytes.addLittleEndian(range.size)
        addUnsigned(bytes, place.file)
        addUnsigned(bytes, place.line)
        bytes.add([1_u8, CallFrame])
        if code.shownResult != NoValue
        {
            .type(code.shownResult)
        }
    }

    private mtd writeVariable(function: u64, index: u32)
    {
        const FrameOp  = 0x91_u8
        const Indirect = 0x06_u8

        let bytes = ref .result.info
        let it    = ref .program.module.functions[function].shown[index]
        let place = .places.placeOf(it.position)
        .begin(it.isParameter ? .Parameter : .Variable, it.name.toString())
        addUnsigned(bytes, place.file)
        addUnsigned(bytes, place.line)
        .type(it.type)

        var expression: Array!{u8}
        expression.add(FrameOp)
        addSigned(ref expression, .program.code.map.shownPlaces[.frames.firsts[function] + 1 + index])
        if it.isIndirect
        {
            expression.add(Indirect)
        }

        bytes.add(cast(u8, expression.count))
        bytes.add(expression.toSlice())
    }

    private mtd begin(record: Record, name = "")
    {
        let bytes = ref .result.info
        bytes.add(cast(u8, record))
        if name.count or not isNameless(record)
        {
            bytes.add(cast([..] const u8, name))
            bytes.add(0_u8)
        }
    }

    // Writes a reference to a type, whose place can come later.
    private mtd type(type: u32)
    {
        .typeUses.add(TypeUse{cast(u32, .result.info.count), type})
        .result.info.addLittleEndian(0_u32)
    }

    private mtd writeType(type: *const IrShownType)
    {
        let bytes = ref .result.info
        let name  = type.name.toString()
        switch type.kind
        {
        case .Bool, .Character, .Text, .Signed, .Unsigned, .Float:
            const Boolean = 0x02_u8
            const Unicode = 0x10_u8
            .begin(.Base, name)
            switch type.kind
            {
            case .Bool:      bytes.add(Boolean)
            case .Character: bytes.add(Unicode)
            case .Text:      bytes.add(0x08_u8)
            case .Signed:    bytes.add(0x05_u8)
            case .Unsigned:  bytes.add(0x07_u8)
            default:         bytes.add(0x04_u8)
            }

            addUnsigned(bytes, type.size)

        case .Address:
            .begin(type.element == NoValue ? .AnyPointer : .Pointer)
            bytes.add(8_u8)
            if type.element != NoValue
            {
                .type(type.element)
            }

        case .Array:
            .begin(.Array)
            .type(type.element)
            .begin(.Bounds)
            addUnsigned(bytes, type.count)
            bytes.add(0_u8)

        case .Structure, .Union:
            .begin(type.kind == .Union ? .Union : .Structure, name)
            addUnsigned(bytes, type.size)
            for ref it in .program.module.shown.membersOf(type) where it.type != NoValue
            {
                .begin(.Member, it.name.toString())
                .type(it.type)
                addUnsigned(bytes, it.value)
            }

            bytes.add(0_u8)

        case .Enumeration:
            let isSigned = .program.module.shown.types[type.element].kind == .Signed
            .begin(.Enumeration, name)
            addUnsigned(bytes, type.size)
            .type(type.element)
            for ref it in .program.module.shown.membersOf(type)
            {
                .begin(isSigned ? .SignedValue : .UnsignedValue, it.name.toString())
                if isSigned
                {
                    addSigned(bytes, Native.signedValue(it.value, type.size))
                }
                else
                {
                    addUnsigned(bytes, it.value)
                }
            }

            bytes.add(0_u8)

        case .Function:
            .begin(type.element == NoValue ? .CodeWithoutResult : .Code)
            if type.element != NoValue
            {
                .type(type.element)
            }

            for ref it in .program.module.shown.membersOf(type) where it.type != NoValue
            {
                .begin(.Argument)
                .type(it.type)
            }

            bytes.add(0_u8)

        case .Opaque:
            .begin(.Unknown, name)
            addUnsigned(bytes, type.size)
        }
    }
}

private func isNameless(record: Record)->bool
{
    switch record
    {
    case .Pointer, .AnyPointer, .Array, .Bounds, .Code,
         .CodeWithoutResult, .Argument, .Block, .ScatteredBlock:
        return true

    default: return false
    }
}
