#global private

using Swag

#test
{
    var expression = expect Parser.RegExp.create(#raw "item[0-9]+")
    let matcher    = expect Text.NameMatcher.create(#raw "item[0-9]+", {regularExpression: true}, ref expression)
    Swag.require(matcher.isMatch("item42"))
    Swag.require(not matcher.isMatch("other42"))
}
