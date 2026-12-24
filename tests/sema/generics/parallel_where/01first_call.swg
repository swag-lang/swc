#global namespace ParallelWhere

// These calls are in different semantic jobs. They request the same constraint while Derived
// is still resolving its array bound.
func first()->u32 => compatible!{Derived}()

#test
{
    Swag.require(first() + second() == 34)
}
