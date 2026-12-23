#global private

/*
The top bit of an unsigned integer is magnitude. An enum of more than 128 `u8` values, a `u8`
dimension and a `u8` constant index above 127 are all ordinary non-negative numbers.
*/
enum WideIndex: u8
{
    V0, V1, V2, V3, V4, V5, V6, V7, V8, V9,
    V10, V11, V12, V13, V14, V15, V16, V17, V18, V19,
    V20, V21, V22, V23, V24, V25, V26, V27, V28, V29,
    V30, V31, V32, V33, V34, V35, V36, V37, V38, V39,
    V40, V41, V42, V43, V44, V45, V46, V47, V48, V49,
    V50, V51, V52, V53, V54, V55, V56, V57, V58, V59,
    V60, V61, V62, V63, V64, V65, V66, V67, V68, V69,
    V70, V71, V72, V73, V74, V75, V76, V77, V78, V79,
    V80, V81, V82, V83, V84, V85, V86, V87, V88, V89,
    V90, V91, V92, V93, V94, V95, V96, V97, V98, V99,
    V100, V101, V102, V103, V104, V105, V106, V107, V108, V109,
    V110, V111, V112, V113, V114, V115, V116, V117, V118, V119,
    V120, V121, V122, V123, V124, V125, V126, V127, V128, V129
}

const UnsignedDim = 200_u8

#test
{
    var byEnum: [WideIndex] u8
    #assert(byEnum.count == 130)
    byEnum[.V129] = 7
    Swag.require(byEnum[.V129] == 7)

    var byCount: [UnsignedDim] u8
    #assert(byCount.count == 200)
    byCount[199_u8] = 3
    let last = ref byCount[199_u8]
    Swag.require(deref last == 3)
}
