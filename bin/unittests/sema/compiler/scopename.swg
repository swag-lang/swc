#global private

#assert(#typeof(#module) == string)
#assert(#module == "Sema")

struct ScopeNameOwner {}

#[Swag.Mixin]
func assertScopedValue(expectedScope: string)
{
    #assert(#scopename == expectedScope)
}

impl ScopeNameOwner
{
    assertScopedValue("ScopeNameOwner")
}
