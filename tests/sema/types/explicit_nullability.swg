#global private

struct ExplicitNullabilityItem {}

alias ExplicitNullabilityRequiredPtr    = *ExplicitNullabilityItem
alias ExplicitNullabilityOptionalString = maybe string

struct ExplicitNullabilityHolder
{
    valuePointer:  *ExplicitNullabilityItem
    blockPointer:  [*] ExplicitNullabilityItem
    slice:         [..] ExplicitNullabilityItem
    text:          string
    ctext:         cstring
    boxed:         any
    reflectedType: typeinfo
    optionalText:  maybe string
}

func explicitNullabilityAccept(
    valuePointer: *ExplicitNullabilityItem,
    blockPointer: [*] ExplicitNullabilityItem,
    slice: [..] ExplicitNullabilityItem,
    text: string,
    ctext: cstring,
    boxed: any,
    reflectedType: typeinfo,
    optionalText: maybe string)
{
    #assert(#typeof(valuePointer) == *ExplicitNullabilityItem)
    #assert(#typeof(blockPointer) == #type [*] ExplicitNullabilityItem)
    #assert(#typeof(slice) == #type [..] ExplicitNullabilityItem)
    #assert(#typeof(text) == string)
    #assert(#typeof(ctext) == cstring)
    #assert(#typeof(boxed) == any)
    #assert(#typeof(reflectedType) == typeinfo)
    #assert(#typeof(optionalText) == maybe string)
}

func explicitNullabilityReturnAlias(value: ExplicitNullabilityRequiredPtr)->ExplicitNullabilityRequiredPtr => value
