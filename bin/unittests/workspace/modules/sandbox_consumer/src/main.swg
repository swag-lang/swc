using Core

#main {}

// The end of the imported library checks that its host set this value.
#init
{
    Swag.getContext().user0 = 43
}

#test
{
    Swag.require(Env.isSandboxed())
}
