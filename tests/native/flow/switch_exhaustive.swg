#global private

enum NonZeroState { Ready = 1, Done }

#[Swag.Safety(.Switch, true)]
func isReadyOrDone(state: NonZeroState)->bool
{
    switch state
    {
    case .Ready, .Done: return true
    }

    return false
}

enum SignedState { Before = -1, After = 1 }

func coveredByRange(state: SignedState)->bool
{
    switch state
    {
    case .Before to .After: return true
    }
}

enum TextState: maybe string { Active = "active", Idle = "idle" }

func isNamed(state: TextState)->bool
{
    switch state
    {
    case .Active, .Idle: return true
    }

    return false
}

enum TextWithEmpty: maybe string { Empty = "", Active = "active" }

func isEmpty(state: TextWithEmpty)->bool
{
    switch state
    {
    case .Empty:  return true
    case .Active: return false
    }
}

enum NamedText: string { Active = "active", Idle = "idle" }

func isActive(state: NamedText)->bool
{
    switch state
    {
    case .Active: return true
    case .Idle:   return false
    }
}

enum NullableStringCase: maybe string { Absent = null, Ready = "ready", Other = "other" }

func nullableStringCaseRank(state: NullableStringCase)->s32
{
    switch state
    {
    case .Absent: return 0
    case .Ready:  return 1
    default:      return 2
    }
}

#test
{
    // Numbers that no member is worth, which only reading bits as an enum makes.
    var unnamedNumber = cast #bit(NonZeroState, 0_s32)
    var insideRange   = cast #bit(SignedState, 0_s32)
    var unnamedText: TextState
    var namedEmpty:  TextWithEmpty
    Swag.memset(ref unnamedText, 0, #sizeof(unnamedText))

    Swag.require(isReadyOrDone(NonZeroState.Ready))
    Swag.require(not isReadyOrDone(unnamedNumber))
    Swag.require(coveredByRange(insideRange))
    Swag.require(isNamed(TextState.Active))
    Swag.require(not isNamed(unnamedText))
    Swag.require(isEmpty(namedEmpty))
    Swag.require(isActive(NamedText.Active))
    Swag.require(nullableStringCaseRank(NullableStringCase.Absent) == 0)
    Swag.require(nullableStringCaseRank(NullableStringCase.Ready) == 1)
    Swag.require(nullableStringCaseRank(NullableStringCase.Other) == 2)
}
