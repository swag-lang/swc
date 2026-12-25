#global private

// A value written before the dot is never dropped.
struct List { count: s32 }

impl List
{
    func empty()->s32 => 0
    mtd broken()
    {
        .clearAll()                    // swc-expected-error {{sema_err_no_receiver}}
    }
}

func clearAll() {}
func record(n: s32) { discard n }
func make()->List => {}

#test
{
    var list: List
    list.clearAll()                    // swc-expected-error {{sema_err_no_receiver}}
    make().clearAll()                  // swc-expected-error {{sema_err_no_receiver}}
    discard list.empty()               // swc-expected-error {{sema_err_no_receiver}}
}
