#global private

struct LetElementsHolder
{
    x:     s32
    bytes: [2] u8
}

interface ILetElements
{
    mtd change();
}

interface ILetElementsReader
{
    mtd const value()->s32;
}

impl ILetElements for LetElementsHolder
{
    mtd impl change() { .x = 7 }
}

impl ILetElementsReader for LetElementsHolder
{
    mtd const impl value()->s32 => .x
}

func letElementsWrite(items: [..] u8) { items[0] = 9 }
func letElementsPoint(items: [*] u8) { items[0] = 9 }
func letElementsRead(items: [..] const u8)->u8 => items[0]
func letElementsChange(item: ILetElements) { item.change() }

// What a 'let' holds stays read-only through a slice, a pointer and an interface.
func letElements()
{
    let bytes: [2] u8 = [1, 2]
    discard letElementsRead(bytes)
    letElementsWrite(bytes)             // swc-expected-error {{sema_err_cannot_cast_const}}
    letElementsPoint(bytes)             // swc-expected-error {{sema_err_cannot_cast_const}}
    letElementsWrite(bytes[0 to 1])     // swc-expected-error {{sema_err_cannot_cast_const}}

    let holder = LetElementsHolder{1, [1, 2]}
    letElementsWrite(holder.bytes)     // swc-expected-error {{sema_err_cannot_cast_const}}
    letElementsChange(holder)          // swc-expected-error {{sema_err_cannot_cast_const}}
    let reader: const ILetElementsReader = holder
    discard reader.value()
}
