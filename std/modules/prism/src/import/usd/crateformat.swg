#global namespace Usd

using Core

// The crate format is little-endian. A file starts with this signature, its version in three
// bytes, and at byte 16 the offset of the table of its sections.
const CrateSignature      = "PXR-USDC"
const CrateBootstrapBytes = 88_u64

// The names of the sections every crate has.
const CrateTokens    = "TOKENS"
const CrateStrings   = "STRINGS"
const CrateFields    = "FIELDS"
const CrateFieldSets = "FIELDSETS"
const CratePaths     = "PATHS"
const CrateSpecs     = "SPECS"

// Ends each group of field indices in the field sets.
const CrateEndOfFieldSet = Swag.U32.Max

// Arrays shorter than this are never compressed, whatever their value says.
const CrateMinCompressedCount = 16_u64

// The type code of `duration`, which version 0.16 added. In memory a duration is a double, and
// only the type name of its attribute or its dictionary entry says more.
const CrateDurationCode = 61_u8

// Minor versions that changed the format. Major is 0 in every file.
const CrateVersionPaddedRecords   = 0_u32     // Path and spec records start with padding, in this one only.
const CrateVersionCompressed      = 4_u32     // Sections are compressed.
const CrateVersionNoRank          = 5_u32     // Arrays have no rank, and integers can be compressed.
const CrateVersionWideCounts      = 7_u32     // Array counts have 64 bits.
const CrateVersionPayloadOffsets  = 8_u32     // Payloads have a layer offset and list edits.
const CrateVersionTimeCodes       = 9_u32
const CrateVersionPathExpressions = 10_u32
const CrateVersionRelocates       = 11_u32
const CrateVersionSplines         = 12_u32
const CrateVersionDurations       = 16_u32

// What a spec describes.
enum CrateSpecType: u32
{
    Attribute    = 1
    Prim         = 6
    Root         = 7
    Relationship = 8
    Variant      = 10
    VariantSet   = 11
}

// Which lists a list edit holds, in the order the format stores them.
#[Swag.EnumFlags]
enum CrateListBits: u8
{
    Explicit     = 1     // The edit replaces the weaker lists. The other bits say which lists follow.
    HasExplicit  = 2
    HasAdded     = 4
    HasDeleted   = 8
    HasOrdered   = 16
    HasPrepended = 32
    HasAppended  = 64
}

// A 64-bit reference to a value: its type, and either the value itself or its offset in the file.
struct CrateRep
{
    raw: u64
}

impl CrateRep
{
    const ArrayBit      = 1_u64 << 63
    const InlinedBit    = 1_u64 << 62
    const CompressedBit = 1_u64 << 61
    const ArrayEditBit  = 1_u64 << 60
    const PayloadMask   = (1_u64 << 48) - 1

    func make(code: u8, flags, payload: u64)->CrateRep => {flags | (cast(u64, code) << 48) | payload}

    // Makes the reference of a value of at most 48 bits held in place.
    func inlined(code: u8, payload: u64)->CrateRep => make(code, InlinedBit, payload)

    mtd const code()->u8           => cast #wrap(u8, .raw >> 48)
    mtd const payload()->u64       => .raw & PayloadMask
    mtd const isArray()->bool      => (.raw & ArrayBit) != 0
    mtd const isInlined()->bool    => (.raw & InlinedBit) != 0
    mtd const isCompressed()->bool => (.raw & CompressedBit) != 0
    mtd const isArrayEdit()->bool  => (.raw & ArrayEditBit) != 0

    // Returns the type of the value, `Invalid` for a code this reader does not know.
    mtd const type()->ValueType
    {
        var code = .code()
        if code == CrateDurationCode
        {
            return .Double
        }

        // Every code up to the last one names a member.
        return code <= cast(u8, ValueType.AnimationBlock) ? deref cast(*const ValueType, ref code) : .Invalid
    }
}

// No type code of a value.
const NoValueType = Swag.U32.Max

// Reports whether the layout's single scalar can be stored compressed in an array.
func crateCompresses(layout: ElementLayout)->bool
{
    if layout.count != 1
    {
        return false
    }

    switch layout.kind
    {
    case .Int, .UInt, .Int64, .UInt64, .Half, .Float, .Double: return true
    case .None, .Bool, .UChar: return false
    }
}
