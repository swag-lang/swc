#global #[Swag.StrictSafety]
#global private

// A source that is not strict can run a closure in several tasks at the same time, and no clause says it.

struct Shown
{
    values: [..] u32
}

func addsInALocal()
{
    var sum: u32
    Core.runInTasks(4, func|ref sum|(_) { sum += 1; })     // swc-expected-error {{strict_err_untrusted_operation}}
}

func writesByNumber(values: [..] u32)
{
    Core.runInTasks(4, func|values|(index) { values[index] = 1; })     // swc-expected-error {{strict_err_untrusted_operation}}
}

func writesBehindAView(values: [..] u32)
{
    let shown = Shown{values}
    Core.runInTasks(4, func|const shown|(index) { shown.values[index] = 1; })     // swc-expected-error {{strict_err_untrusted_operation}}
}

func writesInAFunction(values: [..] u32)
{
    Core.runInTasks(4, func|values|(_) { fillsAll(values); })     // swc-expected-error {{strict_err_untrusted_operation}}
}

func fillsAll(values: [..] u32)
{
    for ref value in values
    {
        deref value = 1
    }
}

func givesAClosureThatItReceived(work: func||(u32))
    where lends work
{
    Core.runInTasks(4, work)     // swc-expected-error {{strict_err_untrusted_operation}}
}

func writesInOneOfTwo(values: [..] u32, isFirst: bool)
{
    let reads  = func|values|(index: u32) { Swag.assert(values[index] != 1); }
    let writes = func|values|(index: u32) { values[index] = 1; }
    Core.runInTasks(4, isFirst ? reads : writes)     // swc-expected-error {{strict_err_untrusted_operation}}
}

// Right: the closure only reads what it captured, and writes in its own variables.
func onlyReads(values: [..] const u32)
{
    Core.runInTasks(4, func|values|(index)
    {
        var sum: u32
        for value in values
        {
            sum += value
        }

        Swag.assert(sum != index)
    })
}

func readsALocal()
{
    var limit = 4_u32
    limit += 1
    Core.runInTasks(4, func|ref limit|(index) { Swag.assert(index < limit); })
}

// Right: somebody read the call.
func saysWhy(values: [..] u32)
{
    #[Swag.Trusted("Each task writes the element of its own number.")]
    scope
    {
        Core.runInTasks(4, func|values|(index) { values[index] = 1; })
    }
}
