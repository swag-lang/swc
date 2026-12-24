#global namespace Gltf

using Core, Core.Math

// Accessor component types.
const ComponentByte          = 5120_u32
const ComponentUnsignedByte  = 5121_u32
const ComponentShort         = 5122_u32
const ComponentUnsignedShort = 5123_u32
const ComponentUnsignedInt   = 5125_u32
const ComponentFloat         = 5126_u32

// Returns the number of components of an accessor type, or zero for an unknown type.
func componentCount(kind: string)->u32
{
    switch kind
    {
    case "SCALAR": return 1
    case "VEC2":   return 2
    case "VEC3":   return 3
    case "VEC4":   return 4
    case "MAT2":   return 4
    case "MAT3":   return 9
    case "MAT4":   return 16
    default:       return 0
    }
}

// Returns the byte size of an accessor component type, or zero for an unknown type.
func componentSize(componentType: u32)->u32
{
    switch componentType
    {
    case ComponentByte, ComponentUnsignedByte:   return 1
    case ComponentShort, ComponentUnsignedShort: return 2
    case ComponentUnsignedInt, ComponentFloat:   return 4
    default: return 0
    }
}

// The encodings an attribute accepts, one bit per component type and normalization.
#[Swag.EnumFlags]
enum Encoding: u32
{
    None    = 0
    Float   = 1 << 0
    Unorm8  = 1 << 1
    Unorm16 = 1 << 2
    Snorm8  = 1 << 3
    Snorm16 = 1 << 4
    Uint8   = 1 << 5
    Uint16  = 1 << 6
    Sint8   = 1 << 7
    Sint16  = 1 << 8
    Uint32  = 1 << 9

    Normalized = Unorm8 | Unorm16 | Snorm8 | Snorm16
    Integer    = Uint8 | Uint16 | Sint8 | Sint16
}

// The validated elements of one accessor, read in place from its buffer view.
struct AccessorData
{
    bytes:         [..] const u8     // Buffer view bytes from the accessor's first element.
    stride:        u64      // Bytes between two elements.
    count:         u64      // Number of elements.
    components:    u32      // Components per element.
    componentType: u32      // glTF component type.
    normalized:    bool     // Whether integer components map to [0, 1] or [-1, 1].
}

impl AccessorData
{
    // Returns the single encoding of the accessor's components.
    mtd const encoding()->Encoding
    {
        switch .componentType
        {
        case ComponentFloat:         return .Float
        case ComponentUnsignedByte:  return .normalized ? .Unorm8 : .Uint8
        case ComponentUnsignedShort: return .normalized ? .Unorm16 : .Uint16
        case ComponentByte:          return .normalized ? .Snorm8 : .Sint8
        case ComponentShort:         return .normalized ? .Snorm16 : .Sint16
        default: return .Uint32
        }
    }

    // Reports whether the accessor holds `components` components in one of the `allowed` encodings.
    mtd const isShaped(components: u32, allowed: Encoding)->bool => .components == components and (.encoding() & allowed) != .None

    // Read the first two, three or four components of one element as floats.
    mtd const vector2(element: u64)->Vector2 => {.float(element, 0), .float(element, 1)}
    mtd const vector3(element: u64)->Vector3 => {.float(element, 0), .float(element, 1), .float(element, 2)}
    mtd const vector4(element: u64)->Vector4 => {.float(element, 0), .float(element, 1), .float(element, 2), .float(element, 3)}

    // Reads one component as a float, normalizing integer components when the accessor says so.
    mtd const float(element: u64, component: u32)->f32
    {
        let offset = element * .stride + component * componentSize(.componentType)
        switch .componentType
        {
        case ComponentFloat:
            return cast #bit(f32, readLittleEndian!{u32}(.bytes, offset))

        case ComponentUnsignedByte:
            let value = cast(f32, .bytes[offset])
            return .normalized ? value / 255 : value

        case ComponentUnsignedShort:
            let value = cast(f32, readLittleEndian!{u16}(.bytes, offset))
            return .normalized ? value / 65535 : value

        case ComponentByte:
            let value = cast(f32, cast #bit(s8, .bytes[offset]))
            return .normalized ? Math.max(value / 127, -1) : value

        case ComponentShort:
            let value = cast(f32, cast #bit(s16, readLittleEndian!{u16}(.bytes, offset)))
            return .normalized ? Math.max(value / 32767, -1) : value

        default:
            return cast(f32, readLittleEndian!{u32}(.bytes, offset))
        }
    }

    // Appends every element to `target` as a vector of floats, `T` being a vector of as many
    // `f32` as the accessor has components, normalizing integer components when it says so.
    mtd const appendVectors!{T}(target: *Array!{T})
        where ends target
    {
        const Components = cast(u32, #sizeof(T) / #sizeof(f32))
        Swag.assert(.components == Components)
        let first = target.count
        target.reserve(first + .count)
        let output = target.storage() + first
        defer target.count = first + .count
        #static if not BIG_ENDIAN
        {
            // A copy of a constant size is faster than the one `readFloats` makes.
            if .componentType == ComponentFloat and .stride != #sizeof(T)
            {
                for element in .count
                {
                    Memory.copy(output + element, .bytes.buffer + element * .stride, #sizeof(T))
                }

                return
            }
        }

        .readFloats(cast([*] f32, output))
    }

    // Writes every component to `output` as a float, one element after the other, normalizing
    // integer components when the accessor says so. Floats keep the bits they are stored with.
    mtd const readFloats(output: [*] f32)
    {
        #static if not BIG_ENDIAN
        {
            switch .componentType
            {
            case ComponentFloat:         .copyFloats(output)
            case ComponentUnsignedByte:  .convertFloats!{u8}(output)
            case ComponentUnsignedShort: .convertFloats!{u16}(output)
            case ComponentByte:          .convertFloats!{s8}(output)
            case ComponentShort:         .convertFloats!{s16}(output)
            default: .readFloatsFrom(output, 0)
            }
        }
        else
        {
            .readFloatsFrom(output, 0)
        }
    }

    // Writes the components of the elements from `first` on, one at a time.
    private mtd const readFloatsFrom(output: [*] f32, first: u64)
    {
        for element in first until .count
        {
            for component in .components
            {
                output[element * .components + component] = .float(element, component)
            }
        }
    }

    private mtd const copyFloats(output: [*] f32)
    {
        let size = .components * #sizeof(f32)
        if .stride == size
        {
            Memory.copy(output, .bytes.buffer, .count * size)
            return
        }

        for element in .count
        {
            Memory.copy(output + element * .components, .bytes.buffer + element * .stride, size)
        }
    }

    // Converts integer components of type `T`, four at a time.
    private mtd const convertFloats!{T}(output: [*] f32)
    {
        // Packed elements are one run of components. Others are read one at a time, as a vector
        // with components to spare: the next element overwrites them.
        let size       = .components * #sizeof(T)
        let isPacked   = .stride == size
        let step       = isPacked ? 4_u64 : cast(u64, .components)
        let stride     = isPacked ? 4 * #sizeof(T) : .stride
        let components = .count * .components
        var written    = 0_u64
        var offset     = 0_u64
        if step <= 4
        {
            const IsSigned = T == s8 or T == s16
            const Scale    = T == u8 ? 255_f32 : T == u16 ? 65535_f32 : T == s8 ? 127_f32 : 32767_f32
            let scale = Simd.splat(.normalized ? Scale : 1_f32)
            let least = Simd.splat(.normalized ? -1_f32 : -32768_f32)
            while components - written >= 4 and offset + 4 * #sizeof(T) <= .bytes.count
            {
                var lanes = loadLanes!{T}(.bytes.buffer + offset) / scale
                #static if IsSigned
                {
                    lanes = Math.max(lanes, least)
                }

                Simd.store(output + written, lanes)
                written += step
                offset  += stride
            }
        }

        .readFloatsFrom(output, written / .components)
    }

    // Appends the components of every element to `target`. They are unsigned integers of 8 or 16 bits.
    mtd const appendJoints(target: *Array!{u16})
        where ends target
    {
        Swag.assert(.componentType == ComponentUnsignedByte or .componentType == ComponentUnsignedShort)
        let first      = target.count
        let components = .count * .components
        target.reserve(first + components)
        let destination = target.storage() + first
        defer target.count = first + components

        var written = 0_u64
        #static if not BIG_ENDIAN
        {
            let size = componentSize(.componentType)
            if .stride == .components * size
            {
                if size == 2
                {
                    Memory.copy(destination, .bytes.buffer, components * 2)
                    return
                }

                while components - written >= 16
                {
                    Simd.store(destination + written, Simd.widen(Simd.load(.bytes.buffer + written)))
                    written += 16
                }
            }
        }

        for index in written until components
        {
            let offset = index / .components * .stride + index % .components * componentSize(.componentType)
            destination[index] = .componentType == ComponentUnsignedByte ? cast(u16, .bytes[offset]) : readLittleEndian!{u16}(.bytes, offset)
        }
    }

    // Appends every element of an unsigned integer scalar accessor to `target` and returns the
    // largest one, or zero without elements.
    mtd const appendIndices(target: *Array!{u32})->u32
        where ends target
    {
        let first = target.count
        target.reserve(first + .count)
        let destination = target.storage() + first
        defer target.count = first + .count

        var largest = 0_u32
        var element = 0_u64
        #static if not BIG_ENDIAN
        {
            if .stride == componentSize(.componentType)
            {
                // Eight indices at a time.
                var maximum = Simd.splatWide(0_u32)
                while .count - element >= 8 and (element + 8) * .stride <= .bytes.count
                {
                    let source = .bytes.buffer + element * .stride
                    var lanes: Simd.U32x8
                    switch .componentType
                    {
                    case ComponentUnsignedByte:
                        let word = deref cast(*const u64, source)
                        lanes = Simd.widen(Simd.widenLow(cast #bit(Simd.U8x16, Simd.splat(word))))

                    case ComponentUnsignedShort:
                        lanes = Simd.widen(Simd.load(cast([*] const u16, source)))

                    default:
                        lanes = Simd.loadWide(cast([*] const u32, source))
                    }

                    Simd.store(destination + element, lanes)
                    maximum = Math.max(maximum, lanes)
                    element += 8
                }

                largest = Simd.maximum(maximum)
            }
        }

        for rest in element until .count
        {
            let index = .index(rest)
            destination[rest] = index
            largest = Math.max(largest, index)
        }

        return largest
    }

    // Reads one unsigned integer scalar.
    mtd const index(element: u64)->u32
    {
        let offset = element * .stride
        switch .componentType
        {
        case ComponentUnsignedByte:  return .bytes[offset]
        case ComponentUnsignedShort: return readLittleEndian!{u16}(.bytes, offset)
        default: return readLittleEndian!{u32}(.bytes, offset)
        }
    }
}

// Reads four integer components as floats, exactly.
#[Swag.Inline]
private func loadLanes!{T}(source: [*] const u8)->Simd.F32x4
{
    var lanes: Simd.U32x4
    #static if #sizeof(T) == 1
    {
        let word  = Simd.splat(deref cast(*const u32, source))
        let bytes = cast #bit(Simd.U8x16, word)
        #static if T == u8
        {
            lanes = Simd.widenLow(Simd.widenLow(bytes))
        }
        else
        {
            lanes = cast #bit(Simd.U32x4, Simd.widenLow(Simd.widenLow(cast #bit(Simd.S8x16, bytes))))
        }
    }
    else
    {
        let words = Simd.splat(deref cast(*const u64, source))
        #static if T == u16
        {
            lanes = Simd.widenLow(cast #bit(Simd.U16x8, words))
        }
        else
        {
            lanes = cast #bit(Simd.U32x4, Simd.widenLow(cast #bit(Simd.S16x8, words)))
        }
    }

    // Added to 1.5 * 2^23, whose float spacing is one, the integer is the difference between two
    // floats.
    const Bias = 12582912_f32
    return cast #bit(Simd.F32x4, lanes + cast #bit(u32, Bias)) - Bias
}
