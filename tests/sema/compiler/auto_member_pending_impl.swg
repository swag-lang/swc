#global private

// The contextual receiver and the with subject are both candidates. The subject's
// mixin member arrives after its impl header has already completed the type.
struct LateMember { unused: s32 }
struct OtherMember { unused: s32 }

impl OtherMember
{
    mtd read()->s32
    {
        var result = 0_s32
        with var target: LateMember
        {
            result = .Id
        }
        return result
    }
}

#[Swag.Mixin]
func declareId()
{
    const Id = #run buildId()
}

impl LateMember
{
    declareId()
}

func buildId()->s32 => 42

#test
{
    var other: OtherMember
    Swag.require(other.read() == 42)
}
