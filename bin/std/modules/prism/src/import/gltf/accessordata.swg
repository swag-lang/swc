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
            return cast #bit(f32, readU32(.bytes, offset))

        case ComponentUnsignedByte:
            let value = cast(f32, .bytes[offset])
            return .normalized ? value / 255 : value

        case ComponentUnsignedShort:
            let value = cast(f32, readU16(.bytes, offset))
            return .normalized ? value / 65535 : value

        case ComponentByte:
            let value = cast(f32, cast #bit(s8, .bytes[offset]))
            return .normalized ? Math.max(value / 127, -1) : value

        case ComponentShort:
            let value = cast(f32, cast #bit(s16, readU16(.bytes, offset)))
            return .normalized ? Math.max(value / 32767, -1) : value

        default:
            return cast(f32, readU32(.bytes, offset))
        }
    }

    // Appends every element to `target` as a vector of floats, `T` being a vector of as many
    // `f32` as the accessor has components, normalizing integer components when it says so.
    //
    // Float elements are copied as they are stored: in one block when tightly packed.
    mtd const appendVectors!{T}(target: *Array!{T})
    {
        const Components = cast(u32, #sizeof(T) / #sizeof(f32))
        Swag.assert(.components == Components)
        let first = target.count
        target.reserve(first + .count)
        let destination = cast([*] u8, target.storage() + first)
        defer target.count = first + .count

        #static if not BIG_ENDIAN
        {
            if .componentType == ComponentFloat
            {
                if .stride == #sizeof(T)
                {
                    Memory.copy(destination, .bytes.buffer, .count * #sizeof(T))
                    return
                }

                for element in .count
                {
                    Memory.copy(destination + element * #sizeof(T), .bytes.buffer + element * .stride, #sizeof(T))
                }

                return
            }
        }

        let lanes = cast([*] f32, destination)
        for element in .count
        {
            for component in Components
            {
                lanes[element * Components + component] = .float(element, component)
            }
        }
    }

    // Appends every element of an unsigned integer scalar accessor to `target` and returns the
    // largest one, or zero without elements.
    mtd const appendIndices(target: *Array!{u32})->u32
    {
        let first = target.count
        target.reserve(first + .count)
        let destination = target.storage() + first
        defer target.count = first + .count

        var largest = 0_u32
        switch .componentType
        {
        case ComponentUnsignedByte:
            for element in .count
            {
                let index = cast(u32, .bytes[element * .stride])
                destination[element] = index
                largest = Math.max(largest, index)
            }

        case ComponentUnsignedShort:
            for element in .count
            {
                let index = cast(u32, readU16(.bytes, element * .stride))
                destination[element] = index
                largest = Math.max(largest, index)
            }

        default:
            for element in .count
            {
                let index = readU32(.bytes, element * .stride)
                destination[element] = index
                largest = Math.max(largest, index)
            }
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
        case ComponentUnsignedShort: return readU16(.bytes, offset)
        default: return readU32(.bytes, offset)
        }
    }
}
