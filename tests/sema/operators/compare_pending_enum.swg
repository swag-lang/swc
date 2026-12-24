// The functions below come first, and their signatures name enums whose storage type is still
// being resolved: a comparison has to wait for it.

func isSame(left, right: PendingKind)->bool          => left == right
func isBefore(left, right: PendingKind)->bool        => left < right
func isSameText(left, right: PendingText)->bool      => left == right
func isDifferentText(left, right: PendingText)->bool => left != right

enum PendingKind: PendingKindStorage
{
    First
    Second
}

enum PendingText: PendingTextStorage
{
    First  = "first"
    Second = "second"
}

alias PendingKindStorage = #decltype(kindStorage(true))
alias PendingTextStorage = #decltype(textStorage())

#[Swag.ConstExpr]
func kindStorage(isSmall: bool)->typeinfo => isSmall ? u8 : u16

#[Swag.ConstExpr]
func textStorage()->typeinfo => string

#test
{
    Swag.require(isSame(PendingKind.First, PendingKind.First))
    Swag.require(not isSame(PendingKind.First, PendingKind.Second))
    Swag.require(isBefore(PendingKind.First, PendingKind.Second))
    Swag.require(isSameText(PendingText.First, PendingText.First))
    Swag.require(isDifferentText(PendingText.First, PendingText.Second))
}
