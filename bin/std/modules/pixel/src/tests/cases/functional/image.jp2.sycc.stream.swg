#global if #command == Swag.CompilerCommand.Test
#global private

using Core

// A lossless 4:2:0 codestream has separate component grids, odd reference origins,
// straight alpha and PCRL packets. The expected pixels come from its source ramps.
#test
{
    const Encoded  = "AAAADGpQICANCocKAAAAFGZ0eXBqcDIgAAAAAGpwMiAAAABPanAyaAAAABZpaGRyAAAACwAAAA0ABAcHAAAAAAAPY29scgEAAAAAABIAAAAiY2RlZgAEAAAAAAABAAEAAAACAAIAAAADAAMAAQAAAAACPmpwMmP/T/9RADIAAAAAABAAAAAQAAAAAwAAAAUAAAAQAAAAEAAAAAAAAAAAAAQHAQEHAgIHAgIHAQH/UgAPAQMAAQACBAQAASIzRP9cAApAQEhIUEhIUP9kACUAAUNyZWF0ZWQgYnkgT3BlbkpQRUcgdmVyc2lvbiAyLjUuM/+QAAoAAAAAAboAAf+Tw+cMDlIfkd8/w+oHn4BUfgGAC3ZigwYHXwlDgcrrOIR56i0OQmVaiJPKkUnk97fPwIp+BVPzKFbtw6Dud9ODXkqHlzAOwFbcVAylxck9SYh7r8NGbp6AF24bxJIBLOSyRfuAgkHuzNBXxpsAL9M63QtO5pRwroRqk9U9jB7qhgLAefdklKLaumtSfYQGYiSA6AxotuAcn8pJH0cnIQnURxLC44uwNJYbJ20HwfIBCMD5AUfaBx+AGAAABv9/CwIzx9oRPwDIfaFADZT0WwZZkj8SWGp48wtTmUnBlg8MDLvHZxANHuwfwPhBBcPqA4+0Cg+oDANInwQfDB8/z8Ai/MMn5hYUwl970taEPwQvX8j2IxF4+Pe9pxo7VFZwmh1IxtrXz7QcCoeM8jUpZ8faEz8AqPwDAA4b9CSfOuhoPw6BrBzc72i7HR8NvDF8/yUfzA4THJ/PwHp+BBPzER+lgl572Y+1NLMj83gw3BdBB+K6W4+tGZ8R1Ct3OzgjyNnUNndlG8BPEN7ALa+fc29jL0crlHz6dcppEfGrJ3i95tbi4ubQGVl9tLRhaj//2Q=="
    const Expected = "AP8A5v9UegT/XIIi/1u4QP972F4///98R///mgA2T7hn///WAD5M9ABGVBIARYwwAGWsTgDHAM/XDjTt8ShOC/8hfin/O5hHAOnKZRP/5IM9/P+hJ+b/vy/4/91J///7dP//GQAlbDcAhwC4QxYA1lcqAPR/MQASk0UAMLpKCk7OXh5s9mNLitpHL6j/M4XG/0eZ5AD/xgIN/9ogDf8Aof3QQ7//3lHd/993+//thRlcAAA3agAAVYwAAHPKNx+R/x1vr/8rfc0A4KTrAO6yCQD/AIpqg/+ocov/xqLhAOSq6QACyvQBINL8CT7/+0BcOTMAenomAJiCLgC2si0E1Lo1DPIAxwBzJD3/kT5X/69opwDNaqkA64SuAAmeyAAnx8EGRfnzOGP/4H+BTgAAn3gAAL16AADbAIcAXABGanoAWn6YAF+rtgBbp9QBU+nyFWf9EDxu/y5omv9MoekAarX9AIjc/xSm2P4QxA3/AEVL//9jWf//gXr//58AM3+9ACW72wAzyfkCNPAXKFr/NVujAFNpsQBxirAAj7DWAK0A/wAu/1R6TP9cgmr/W7iI/3vYpj///8RH///iADZPAABWbx4AVac8AF2vWgBc5ngffP+WAMcAF9cONDXxKE5T/yF+cf87mI8A6cqtE//kyz38/+lX//8Hgf//JQApe0MAIqxhADzGfwCHAAAAmwAeAK8APADDAFoA1wB4AOsAlgD/ALQA/wDSAP8A8AH/AA4V/wAsKf8ASj3/Dmg="
    let source = expect Base64.decode(Encoded)
    let oracle = expect Base64.decode(Expected)
    let probe  = expect Image.decode("odd-origin.jp2", source.toSlice(), {decodePixels: false})
    Swag.require(probe.width == 13 and probe.height == 11 and probe.pixelFormat == .RGBA8)
    Swag.require(probe.pixels.count == 0)
    let image = expect Image.decode("odd-origin.jp2", source.toSlice())
    Swag.require(Slice.equals(image.pixels.toSlice(), oracle.toSlice()))
}
