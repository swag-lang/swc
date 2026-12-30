#run
{
    Swag.getContext().user0 = 0x1234_ABCD
    Swag.assert(SharedArtifactProvider.answer() == 42)
    Swag.assert(SharedArtifactProvider.contextValue() == 0x1234_ABCD)
    let matchingArguments = SharedArtifactProvider.verifyArguments(Swag.args())
    Swag.assert(matchingArguments)
    Swag.print("compile-time shared artifact passed\n")
}

#main {}
