#global private

// Tags need not be consecutive. Aliases name the same tag value.
enum Kind: s16
{
    Hidden = -100
    Number = -37
    Alternate = 300
    SameNumber = .Number
    Empty = 650
}

#[Swag.ReflectPublic]
union Choice(Kind)
{
    private case .Hidden: hidden: u8
    public case .Number, .Alternate: number: s64
}

struct Plain { value: s64 }
union Untagged { value: s64 }

const ChoiceInfo = #typeof(Choice)
const CaseInfo   = unwrap ChoiceInfo.unionInfo()

#assert(CaseInfo.cases.count == 2)
#assert(CaseInfo.cases[0].bits == 65499)
#assert(CaseInfo.cases[1].bits == 300)
const PlainInfo    = #typeof(Plain)
const UntaggedInfo = #typeof(Untagged)
#assert(PlainInfo.unionInfo() == null)
#assert(UntaggedInfo.unionInfo() == null)

#test
{
    var userDescriptor: Swag.TypeInfoStruct
    userDescriptor.flags = .TaggedUnion
    Swag.require(userDescriptor.unionInfo() == null)

    let value: Choice = .Alternate{42}
    let kind          = Swag.kindOf(value)
    let descriptor    = unwrap ChoiceInfo.unionInfo()
    let fields        = unwrap ChoiceInfo.fields
    Swag.require(ChoiceInfo.flags & Swag.TypeInfoFlags.TaggedUnion != .Zero)
    Swag.require(descriptor.tag == cast(*const Swag.TypeInfoEnum, #typeof(Kind)))
    Swag.require(fields.count == 1)
    for mapped in descriptor.cases
    {
        Swag.require(mapped.fieldIndex == 0)
        Swag.require(fields[mapped.fieldIndex].name() == "number")
        Swag.require(fields[mapped.fieldIndex].offset == #offsetof(Choice.number))
    }

    Swag.require(cast(s16, kind) == 300)
}

#test
{
    enum Code: u64 { Empty, Large = 0xFEDC_BA98_7654_3210 }
    struct Container
    {
        payload: union(Code)
        {
            case .Large: data: u8
        } = .Empty
    }

    let info       = #typeof(Container.payload)
    let descriptor = unwrap info.unionInfo()
    Swag.require(descriptor.cases.count == 1)
    Swag.require(descriptor.cases[0].bits == 0xFEDC_BA98_7654_3210)
    Swag.require(descriptor.cases[0].fieldIndex == 0)
}
