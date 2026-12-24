#global namespace MacroGenericLocalCrossFile

// The macros live in 'macro_generic_local_cross_file_decl.swg'.

#test
{
    Swag.require(macTwice(21) == 42)
    Swag.require(mixTwice(4) == 8)
    Swag.require(macTwoInstances(3) == 7.0)
}
