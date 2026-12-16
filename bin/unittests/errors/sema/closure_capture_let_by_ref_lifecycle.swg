#global private

// A 'let' of a type with a lifecycle (an owning string) captured by reference is rejected with
// its own diagnostic, from a free function, from a method that names its receiver, and from a
// closure that returns it: no later pass may meet the half-built capture.

struct CaptureLifeText
{
    data:  maybe *u8 = null
    count: u64       = 0
}

impl CaptureLifeText
{
    mtd opDrop() {}
    mtd opPostCopy() {}

    #[Swag.Implicit]
    mtd opSet(source: string) { .count = source.count }
}

struct CaptureLifeOwner
{
    name: CaptureLifeText
    n:    s32
}

impl CaptureLifeOwner
{
    mtd direct()
    {
        let text: CaptureLifeText = "hello"
        let bad = func|ref text|()->bool => text.count != 0     // swc-expected-error {{sema_err_closure_capture_let_by_ref}}
        discard bad
    }

    mtd receiverAlias()
    {
        let text: CaptureLifeText = "hello"
        let bad = func|ref text|()->bool => text.count != 0 and .n != 0     // swc-expected-error {{sema_err_closure_capture_let_by_ref}}
        discard bad
    }

    mtd renamed()
    {
        let text: CaptureLifeText = "hello"
        let bad = func|ref other = text|()->bool => other.count != 0     // swc-expected-error {{sema_err_closure_capture_let_by_ref}}
        discard bad
    }
}

func captureLifeReturned()
{
    let text: CaptureLifeText = "hello"
    let bad = func|ref text|()->CaptureLifeText => text     // swc-expected-error {{sema_err_closure_capture_let_by_ref}}
    discard bad
}
