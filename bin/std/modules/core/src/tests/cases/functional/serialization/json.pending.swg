#global if #command == Swag.CompilerCommand.Test
#global private

using Swag

struct PendingInner
{
    a: s32
    b: s32
}

struct PendingOuter
{
    first:  PendingInner
    empty:  PendingInner
    second: PendingInner
    last:   s32
}

// The first key of an object starts an empty range of pending properties: at the outermost
// object, in a nested object, after an empty object, and in a sibling object once the previous
// one has given its properties back. Each reads under bound checks, and a reused decoder starts
// from an empty pending list again.
#test
{
    const Source = "{\"first\":{\"a\":1,\"b\":2},\"empty\":{},\"second\":{\"b\":4,\"a\":3},\"last\":5}"
    var decoder: Serialization.Decoder!{Serialization.Read.Json}
    for 2
    {
        let decoded = expect decoder.readAll!{PendingOuter}(Source)
        defer Memory.delete(decoded)
        Swag.require(decoded.first.a == 1 and decoded.first.b == 2)
        Swag.require(decoded.empty.a == 0 and decoded.empty.b == 0)
        Swag.require(decoded.second.a == 3 and decoded.second.b == 4 and decoded.last == 5)
    }

    // A duplicate first key of a nested object is still found.
    var outcome: Swag.Error
    catch CoreTests.readAndDelete!{PendingOuter, Serialization.Read.Json}(ref decoder, "{\"first\":{\"a\":1,\"a\":2}}") into outcome
    Swag.require(Errors.message(outcome.value()) == "JSON object contains a duplicate property")
}
