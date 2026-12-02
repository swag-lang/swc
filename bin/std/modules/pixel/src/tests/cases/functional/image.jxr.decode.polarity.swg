#global if #command == Swag.CompilerCommand.Test

using Swag, Core

#test
{
    const BilevelBlack = "SUm8ASAAAAAkw91vA07+S7GFPXd2jckFAAAAAAAAAAAIAAG8AQAQAAAACAAAAAK8BAABAAAAAAAAAIC8BAABAAAACAAAAIG8BAABAAAAAgAAAIK8CwABAAAAAACQQoO8CwABAAAAAACQQsC8BAABAAAAhgAAAMG8BAABAAAAPwAAAAAAAABXTVBIT1RPABEAwA8ABwABAIAgCAAABG//AAEAAAEABoMBnAAGAAAACsxE+Bve1gE3vJyXXJdYBN7yYBI/gYA="
    let encoded = expect Base64.decode(BilevelBlack)
    let decoded = expect Image.decode("black-is-one.jxr", encoded.toSlice())
    Swag.require(decoded.width == 8 and decoded.height == 2 and decoded.pixelFormat == .Gray8)
    const Expected: [16]u8 = [0, 255, 255, 0, 255, 0, 0, 0, 0, 0, 0, 255, 255, 0, 0, 255]
    Swag.require(Slice.equals(decoded.pixels.toSlice(), Expected))
}
