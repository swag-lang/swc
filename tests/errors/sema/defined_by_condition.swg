#global private

// A condition around a declaration cannot ask whether a declaration of its module exists when a condition also
// decides it: the outcome would depend on the order of the files.

#static if not #defined(DefinedRightChoice)     // swc-expected-error {{sema_err_defined_by_condition}}
{
    const DefinedLeftChoice = 1
}

#static if not #defined(DefinedLeftChoice)     // swc-expected-error {{sema_err_defined_by_condition}}
{
    const DefinedRightChoice = 2
}

// What no condition declares exists before all of them.
const DefinedAlways = 3

#static if #defined(DefinedAlways) and not #defined(DefinedNowhere)
{
    const DefinedOk = 4
}

#assert(#defined(DefinedOk))

struct DefinedOwner
{
    #static if not #defined(DefinedOwner.later)     // swc-expected-error {{sema_err_defined_by_condition}}
    {
        first: s32
    }

    #static if true
    {
        later: s32
    }
}
