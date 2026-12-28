#global export

alias DepResultWord = u32

// Source exports replay these signatures when their imported bodies are requested.
#[Swag.Inline]
func depInlineNamedResult(value: DepResultWord)->struct {succeeded: bool, errorCode: DepResultWord}
{
    let succeeded = value == 0
    return {succeeded: succeeded, errorCode: value}
}

#[Swag.NoInline]
func depNamedResult(value: DepResultWord)->struct {succeeded: bool, errorCode: DepResultWord}
{
    let succeeded = value == 0
    return {succeeded: succeeded, errorCode: value}
}

#[Swag.NoInline]
func depAnonymousUnionResult(value: DepResultWord)->union { bits: DepResultWord, signedBits: s32 }
{
    var result: #returntype
    result.bits = value
    return result
}
