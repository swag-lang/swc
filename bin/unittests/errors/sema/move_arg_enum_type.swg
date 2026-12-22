#global private

// Copying a value into a '#move' parameter keeps its type, as for a by-value parameter: neither
// another enum nor the integer that stores the enum converts on the way.
enum MoveArgChannel
{
    Red
    Green
}

enum MoveArgRendition
{
    Composite
    Red
}

func takeChannel(channel: #move MoveArgChannel)->s32 => cast(s32, channel)

#test
{
    discard takeChannel(MoveArgChannel.Green)
    discard takeChannel(MoveArgRendition.Red)     // swc-expected-error {{sema_err_cannot_cast}}
}

#test
{
    let rendition = MoveArgRendition.Red
    discard takeChannel(rendition)     // swc-expected-error {{sema_err_cannot_cast}}
}

#test
{
    let index: s32 = 1
    discard takeChannel(index)     // swc-expected-error {{sema_err_cannot_cast}}
}
