#global private

var executionCount: s32
var executionDelay: s32

func incrementExecutionCount()->s32
{
    let previous = executionCount
    // Keep the evaluation long enough to exercise the optimized compile-time path.
    var remaining = 100_000
    while remaining != 0
    {
        executionDelay += 1
        remaining      -= 1
    }
    executionCount = previous + 1
    return executionCount
}

func readExecutionCount(_, _, _, _, _, _, _, _: s32)->s32 => executionCount

const execution0 = #run incrementExecutionCount()
const execution1 = #run incrementExecutionCount()
const execution2 = #run incrementExecutionCount()
const execution3 = #run incrementExecutionCount()
const execution4 = #run incrementExecutionCount()
const execution5 = #run incrementExecutionCount()
const execution6 = #run incrementExecutionCount()
const execution7 = #run incrementExecutionCount()

// Each argument makes this evaluation depend on all the earlier ones.
const finalExecutionCount = #run readExecutionCount(execution0, execution1, execution2, execution3, execution4, execution5, execution6, execution7)

#test
{
    #assert(execution0 == 1 and execution1 == 1 and execution2 == 1 and execution3 == 1)
    #assert(execution4 == 1 and execution5 == 1 and execution6 == 1 and execution7 == 1)
    #assert(finalExecutionCount == 0)
    Swag.require(executionCount == 0)
}
