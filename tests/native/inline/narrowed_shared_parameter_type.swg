#global private

// A pointer that the caller's flow proves non-null keeps its proof in an inlined body, whether
// its parameter has a type of its own or shares it with others.

#[Swag.Inline]
func second(source: [*] const u16)->u16 => source[1]

#[Swag.Inline]
func copyShared(target, source: [*] u16)
{
    target[0] = second(source + 1)
}

#[Swag.Inline]
func copySeparate(target: [*] u16, source: [*] u16)
{
    target[0] = second(source + 1)
}

func copyBound(target: [*] u16, source: maybe [*] u16)
{
    if let known = source
    {
        copyShared(target, known)
        copySeparate(target + 1, known)
    }
}

func copyTested(target: [*] u16, source: maybe [*] u16)
{
    if source
    {
        copyShared(target, source)
        copySeparate(target + 1, source)
    }
}

#test
{
    var source = [1_u16, 2, 3]
    var bound:  [2] u16
    var tested: [2] u16
    copyBound(ref bound[0], ref source[0])
    copyTested(ref tested[0], ref source[0])
    Swag.require(bound[0] == 3 and bound[1] == 3)
    Swag.require(tested[0] == 3 and tested[1] == 3)

    copyBound(ref bound[0], null)
    copyTested(ref tested[0], null)
    Swag.require(bound[0] == 3 and tested[0] == 3)
}
