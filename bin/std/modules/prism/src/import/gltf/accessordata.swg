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
