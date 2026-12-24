#global private

struct ConstantAddressPair
{
    first:  u32
    second: u32
}

const SharedBytes: [2] u8 = [17, 29]

func sharedAddressA()->*const u8 => ref SharedBytes[0]
func sharedAddressB()->*const u8 => ref SharedBytes[0]
func sharedAddressC()->*const u8 => ref SharedBytes[0]

// Compile this body, but never execute it: constant folding must not read an arbitrary address.
func explicitAddressRemainsRuntime()->u8
{
    const pointer = cast(*const u8, 1234_u64)
    return deref pointer
}

// A known aggregate value still has addressable storage. Capturing that address must
// neither discard the enclosing test nor confuse its bytes with the address itself.
#test
{
    Swag.setWorkerCount(4)
    let bytes: [2] u8 = [17, 29]
    let bytesPtr      = ref bytes
    let pair          = ConstantAddressPair{31, 47}
    let pairPtr       = ref pair
    let secondPtr     = ref pair.second
    Swag.require(secondPtr == ref pairPtr.second)
    var sums: [3] u32
    parallel for |bytesPtr, pairPtr, ref sums| index in 3
    {
        sums[index] = (deref bytesPtr)[0] + (deref bytesPtr)[1] + pairPtr.first + pairPtr.second
    }
    for value in sums
    {
        Swag.require(value == 124)
    }

    let number    = 73_u32
    let numberPtr = ref number
    #assert(deref numberPtr == 73)
    Swag.require(deref numberPtr == 73)
    Swag.require(numberPtr == ref number)
    Swag.require(bytesPtr == ref bytes)
    Swag.require(ref bytes[1] == ref ((deref bytesPtr)[1]))

    // Persistent storage containing pointers must relocate its pointees in native output too.
    var pointerPtr = ref numberPtr
    Swag.require(deref deref pointerPtr == 73)
    Swag.require(pointerPtr == ref numberPtr)
    let text    = "captured constant"
    var textPtr = ref text
    Swag.require(deref textPtr == "captured constant")

    let raw    = cast(*void, 1234_u64)
    let rawPtr = ref raw
    Swag.require(cast(u64, deref rawPtr) == 1234)
    let enabled    = true
    let enabledPtr = ref enabled
    Swag.require(deref enabledPtr)

    // Independently compiled functions must agree on one constant allocation.
    let shared = ref SharedBytes[0]
    Swag.require(sharedAddressA() == shared)
    Swag.require(sharedAddressB() == shared)
    Swag.require(sharedAddressC() == shared)
    let element = ref SharedBytes[1]
    Swag.require(ref deref element == element)
}
