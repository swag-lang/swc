#global namespace Serialization
#global namespace Read

using Swag, Core.Errors

// Reads an array of native values at once, where a type and an address say. The callers of a decoder answer for both, so
// this source stays outside of the strict code; the values are read by the functions of [[Json]] and [[Xml]].

impl Json
{
    private mtd readPrimitiveSequence!{NT}(data: *u8, count: *u64, dynamic: bool) fail
    {
        let destination = dynamic ? cast(*Array!{NT}, data) : null
        #static if NT == bool
        {
            let cached = .cachedBooleanCount()
            if cached and destination
            {
                destination.resize(cached)
                .readCachedBooleans(destination.toSlice())
                deref count = cached
                return
            }

            if cached and cached == deref count
            {
                .readCachedBooleans(Swag.makeSlice(cast([*] bool, data), cached))
                return
            }
        }

        var values: Array!{NT}
        if destination
        {
            values.allocator = destination.allocator
        }

        let sizeBound = .remainingBytes().count / (NT == bool ? 5 : 2) + 1
        values.reserve(Math.min(destination ? destination.count : deref count, sizeBound))
        try .readPrimitiveValues(ref values, destination ? U64.Max : deref count)

        // The closing bracket has been validated. Leave it for endSequence to consume.
        if destination
        {
            deref count = values.count
            Serialization.replaceArray(destination, ref values)
            return
        }

        if values.count != deref count
        {
            fail .getError("JSON array has fewer values than its destination")
        }

        if values.count
        {
            Memory.copy(data, values.storage(), values.count * #sizeof(NT))
        }
    }

    private mtd tryReadPrimitiveSequence(type: maybe typeinfo, data: *u8, count: *u64)->bool fail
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
        let dynamic    = dynamicType != null
        switch nativeType.nativeKind
        {
        case .Bool: try .readPrimitiveSequence!{bool}(data, count, dynamic)
        case .S8:   try .readPrimitiveSequence!{s8}(data, count, dynamic)
        case .S16:  try .readPrimitiveSequence!{s16}(data, count, dynamic)
        case .S32:  try .readPrimitiveSequence!{s32}(data, count, dynamic)
        case .S64:  try .readPrimitiveSequence!{s64}(data, count, dynamic)
        case .U8:   try .readPrimitiveSequence!{u8}(data, count, dynamic)
        case .U16:  try .readPrimitiveSequence!{u16}(data, count, dynamic)
        case .U32:  try .readPrimitiveSequence!{u32}(data, count, dynamic)
        case .U64:  try .readPrimitiveSequence!{u64}(data, count, dynamic)
        case .F32:  try .readPrimitiveSequence!{f32}(data, count, dynamic)
        case .F64:  try .readPrimitiveSequence!{f64}(data, count, dynamic)
        default:    return false
        }

        return true
    }
}

public impl Json
{
    // Begins an array.
    mtd beginSequence(type: maybe typeinfo, data: maybe *u8, count: *u64)->bool fail
        where ends data
        where ends .stringRanges
    {
        .zapBlanks()
        try .expectByte('[', "JSON array is missing its opening bracket")
        if .containerDepth == (.containerKinds).count
        {
            fail .getError("JSON nesting is too deep")
        }

        let treated = data and (try .tryReadPrimitiveSequence(type, data, count))
        .enterSequence()
        return treated
    }
}

impl Xml
{
    private mtd readFixedNativeSequence!{NT}(data: *u8, count: u64) fail
    {
        if not count
        {
            return
        }

        // Every native value consumes at least one byte. Bound the scratch space even on short input.
        const InlineCount = 32
        let capacity = Math.min(count, .stream.remainingBytes().count)
        let size     = capacity * #sizeof(NT)
        var local: [InlineCount] NT
        var heap:  maybe [*] void
        var staged   = cast([*] NT, ref local[0])
        if capacity > InlineCount
        {
            heap   = Memory.alloc(size, alignment: #alignof(NT))
            staged = cast([*] NT, unwrap heap)
        }

        defer if heap
        {
            Memory.free(heap, size)
        }

        for index in capacity
        {
            staged[index] = try .readNative!{NT}()
        }

        if capacity != count
        {
            fail .getError("XML sequence has fewer values than its destination")
        }

        Memory.copy(data, staged, size)
    }

    private mtd readNativeSequence!{NT}(data: *u8, count: *u64, dynamic: bool) fail
    {
        if not dynamic
        {
            // Fixed arrays can share their enclosing element with adjacent arrays or raw values.
            try .readFixedNativeSequence!{NT}(data, deref count)
            return
        }

        let destination = cast(*Array!{NT}, data)
        var values: Array!{NT}
        values.allocator = destination.allocator
        try .readElementValues(ref values, destination.count)
        deref count = values.count
        replaceArray(destination, ref values)
    }
}

public impl Xml
{
    // Begins a sequence and returns whether it read a complete native array.
    mtd beginSequence(type: maybe typeinfo, data: maybe *u8, count: *u64)->bool fail
        where ends data
    {
        let dynamicType = Reflection.dynamicArrayElementType(type)
        let elementType = dynamicType orelse type
        if not elementType or not data or .stackTags.isEmpty()
        {
            return false
        }

        let resolved = Reflection.resolveAliases(elementType)
        if not Reflection.isNative(resolved)
        {
            return false
        }

        let nativeType = assume cast(*const TypeInfoNative, resolved)
        let dynamic    = dynamicType != null
        switch nativeType.nativeKind
        {
        case .Bool:       try .readNativeSequence!{bool}(data, count, dynamic)
        case .S8:         try .readNativeSequence!{s8}(data, count, dynamic)
        case .S16:        try .readNativeSequence!{s16}(data, count, dynamic)
        case .S32:        try .readNativeSequence!{s32}(data, count, dynamic)
        case .S64:        try .readNativeSequence!{s64}(data, count, dynamic)
        case .U8:         try .readNativeSequence!{u8}(data, count, dynamic)
        case .U16:        try .readNativeSequence!{u16}(data, count, dynamic)
        case .U32, .Rune: try .readNativeSequence!{u32}(data, count, dynamic)
        case .U64:        try .readNativeSequence!{u64}(data, count, dynamic)
        case .F32:        try .readNativeSequence!{f32}(data, count, dynamic)
        case .F64:        try .readNativeSequence!{f64}(data, count, dynamic)
        default:          return false
        }

        return true
    }
}
