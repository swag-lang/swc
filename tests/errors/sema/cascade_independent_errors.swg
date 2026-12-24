#global private

// A failed declaration reports its own error once. Whatever uses it stays silent, and an
// independent error beside it stays visible: each marker below is the only report of its group.

const CascadeBad  = cascadeMissingValue     // swc-expected-error {{sema_err_unknown_symbol}}
const CascadeNext = CascadeBad + 1
func cascadeUseNext()->s32 => CascadeNext

alias CascadeBadAlias = CascadeMissingType     // swc-expected-error {{sema_err_unknown_symbol}}
func cascadeTakes(x: CascadeBadAlias) {}
var cascadeGlobal: CascadeBadAlias

struct CascadeHolder
{
    value: CascadeMissingField     // swc-expected-error {{sema_err_unknown_symbol}}
}
func cascadeReadHolder(h: CascadeHolder)->s32 => h.value

struct CascadeBroken
{
    value: CascadeMissingMember     // swc-expected-error {{sema_err_unknown_symbol}}
}
impl CascadeBroken
{
    mtd get()->s32   => .value
    mtd twice()->s32 => .get() * 2
}
func cascadeCallBroken(b: CascadeBroken)->s32 => b.twice()

func cascadeFailedReturn()->CascadeMissingReturn => 0     // swc-expected-error {{sema_err_unknown_symbol}}
func cascadeUseReturn()
{
    let x = cascadeFailedReturn()
    let y = x.member
    discard y
}

func cascadeIndependent()->s32 => cascadeUnrelatedMissing     // swc-expected-error {{sema_err_unknown_symbol}}
