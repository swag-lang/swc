#global namespace Serialization
#global namespace Write

using Swag

// Writes an array of native values at once, where a type and an address say. The callers of an encoder answer for both, so
// this source stays outside of the strict code; the values are written by the functions of [[Json]] and [[Xml]].

impl Json
{
    private mtd tryWritePrimitiveSequence(type: maybe typeinfo, data: *const void, count: u64, separator: [..] const u8)->bool
    {
        let dynamicType = Reflection.dynamicArrayElementType(type)
        let candidate   = dynamicType orelse type
        if not candidate
        {
            return false
        }

        let elementType = Reflection.resolveAliases(candidate)
        if not Reflection.isNative(elementType)
        {
            return false
        }

        let nativeType = assume cast(*const TypeInfoNative, elementType)
        var source     = cast([*] const u8, data)
        if dynamicType and count
        {
            source = unwrap (cast(*const Array!{u8}, data)).buffer
        }

        switch nativeType.nativeKind
        {
        case .Bool: .writeLiteralSequence(Swag.makeSlice(cast([*] const bool, source), count), separator)
        case .S8:   .writeLiteralSequence(Swag.makeSlice(cast([*] const s8, source), count), separator)
        case .S16:  .writeLiteralSequence(Swag.makeSlice(cast([*] const s16, source), count), separator)
        case .S32:  .writeLiteralSequence(Swag.makeSlice(cast([*] const s32, source), count), separator)
        case .S64:  .writeLiteralSequence(Swag.makeSlice(cast([*] const s64, source), count), separator)
        case .U8:   .writeLiteralSequence(Swag.makeSlice(source, count), separator)
        case .U16:  .writeLiteralSequence(Swag.makeSlice(cast([*] const u16, source), count), separator)
        case .U32:  .writeLiteralSequence(Swag.makeSlice(cast([*] const u32, source), count), separator)
        case .U64:  .writeLiteralSequence(Swag.makeSlice(cast([*] const u64, source), count), separator)
        case .F32:  .writeFloatSequence(Swag.makeSlice(cast([*] const f32, source), count), separator)
        case .F64:  .writeFloatSequence(Swag.makeSlice(cast([*] const f64, source), count), separator)
        default:    return false
        }

        return true
    }
}

public impl Json
{
    // Begins a JSON array and writes its values at once when they are native.
    #[Swag.NeedsTrust("nothing says that the address shows a value of the type that the description states")]
    mtd beginSequence(type: maybe typeinfo, data: maybe *const void, count: u64)->bool
        where ends .output.firstBucket
    {
        .openContainer("[")
        if not data
        {
            return false
        }

        const MaxBatchedIndent = 128
        let columns = .options.saveBlanks ? cast(u64, .indent) * .options.indentLevel : 0
        if columns > MaxBatchedIndent
        {
            return false
        }

        var separator: [MaxBatchedIndent + 2] u8
        separator[0] = ','
        separator[1] = '\n'
        Slice.fill(separator[2 until 2 + columns], ' '_u8)
        let width   = .options.saveBlanks ? columns + 2 : 1
        let handled = .tryWritePrimitiveSequence(type, data, count, separator[until width])
        if handled and count
        {
            .lastSeekValue = .output.position()
        }

        return handled
    }
}

public impl Xml
{
    // Begins a sequence and returns whether it wrote all native values.
    #[Swag.NeedsTrust("nothing says that the address shows a value of the type that the description states")]
    mtd beginSequence(type: maybe typeinfo, data: maybe *const void, count: u64)->bool
        where ends .sequenceCounts
        where ends .sequenceStructDepths
        where ends .output.firstBucket
    {
        let dynamicElementType = Reflection.dynamicArrayElementType(type)
        let elementType        = dynamicElementType orelse type
        .enterSequence(elementType, dynamicElementType != null, count)
        if not data or not count or not elementType
        {
            return false
        }

        let resolved = Reflection.resolveAliases(elementType)
        if not Reflection.isNative(resolved)
        {
            return false
        }

        let nativeType = assume cast(*const TypeInfoNative, resolved)
        let source     = dynamicElementType ? (cast(*const Array!{u8}, data)).storage() : cast([*] const u8, data)
        switch nativeType.nativeKind
        {
        case .Bool:       .writeNativeSequence(Swag.makeSlice(cast([*] const bool, source), count))
        case .S8:         .writeNativeSequence(Swag.makeSlice(cast([*] const s8, source), count))
        case .S16:        .writeNativeSequence(Swag.makeSlice(cast([*] const s16, source), count))
        case .S32:        .writeNativeSequence(Swag.makeSlice(cast([*] const s32, source), count))
        case .S64:        .writeNativeSequence(Swag.makeSlice(cast([*] const s64, source), count))
        case .U8:         .writeNativeSequence(Swag.makeSlice(source, count))
        case .U16:        .writeNativeSequence(Swag.makeSlice(cast([*] const u16, source), count))
        case .U32, .Rune: .writeNativeSequence(Swag.makeSlice(cast([*] const u32, source), count))
        case .U64:        .writeNativeSequence(Swag.makeSlice(cast([*] const u64, source), count))
        case .F32:        .writeNativeSequence(Swag.makeSlice(cast([*] const f32, source), count))
        case .F64:        .writeNativeSequence(Swag.makeSlice(cast([*] const f64, source), count))
        default:          return false
        }

        return true
    }
}
