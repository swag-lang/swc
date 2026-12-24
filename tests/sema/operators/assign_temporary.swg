#global private

// A call that returns by value yields a copy, and writing into it is rejected
// (see 'errors/sema/sema_err_assign_to_temporary.swg'). Every write below reaches
// storage that outlives the statement, so it stays legal.

struct TemporaryLegalPair
{
    x: s32
    y: s32
}

struct TemporaryLegalView
{
    pair:   *TemporaryLegalPair
    values: [..] s32
}

struct TemporaryLegalStack
{
    items: [2] TemporaryLegalPair
}

impl TemporaryLegalStack
{
    mtd backPtr()->*TemporaryLegalPair => ref .items[1]

    mtd resetBack()
    {
        .backPtr().x = 0
        .items[1].y  = 0
    }
}

var temporaryLegalPair:   TemporaryLegalPair
var temporaryLegalValues: [3] s32

func temporaryLegalPairPtr()->*TemporaryLegalPair => ref temporaryLegalPair
func temporaryLegalSlice()->[..] s32 => temporaryLegalValues[0 to 2]
func temporaryLegalMakeView()->TemporaryLegalView => {ref temporaryLegalPair, temporaryLegalValues[0 to 2]}

func semaTest001()
{
    // A returned pointer designates the caller's storage.
    temporaryLegalPairPtr().x = 1
    temporaryLegalPairPtr().y += 2
}

func semaTest002()
{
    // A returned slice designates the storage it was taken from.
    temporaryLegalSlice()[0] = 3
    temporaryLegalSlice()[1] += 4
}

func semaTest003()
{
    // A pointer or slice field of a returned copy still reaches the original storage.
    temporaryLegalMakeView().pair.x    = 5
    temporaryLegalMakeView().values[2] = 6
}

func semaTest004()
{
    // A copy stored in a variable is ordinary storage.
    var pair = temporaryLegalPairPtr()
    pair.x = 7

    with var copy = deref temporaryLegalPairPtr()
    {
        .y = 8
    }

    var stack: TemporaryLegalStack
    stack.backPtr().x = 9
    stack.resetBack()
}
