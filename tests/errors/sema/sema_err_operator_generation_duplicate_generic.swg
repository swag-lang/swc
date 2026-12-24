#global private

#[Swag.Operators(opEquals)]     // swc-expected-error {{sema_err_operator_generation_duplicate}}
struct DuplicateGeneratedGenericEquals!{T}
{
    value: T
}

impl DuplicateGeneratedGenericEquals
{
    mtd const opEquals(other: DuplicateGeneratedGenericEquals)->bool
    {
        return .value == other.value
    }
}

var trigger: DuplicateGeneratedGenericEquals!{s32}
