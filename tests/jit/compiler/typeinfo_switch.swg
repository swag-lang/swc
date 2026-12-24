#global private

#test
{
    func switchOnStoredLiteralTypeValue()->s32
    {
        let info = #typeof([1, 2.5])
        switch info
        {
        case #type [2] const f32:
            return 42
        case #type [2] const s32:
            return -1
        default:
            return 0
        }
    }

    const V = #run switchOnStoredLiteralTypeValue()
    #assert(V == 42)
}
