#global export
#global if #os == Swag.TargetOs.Windows
#global namespace Gdiplus
#global #[Swag.StrictSafety, Swag.NeverLocks]

#foreignlib("gdiplus")
#[Swag.Strict]
{
    alias GpStatus       = s32
    alias GpGraphics     = void
    alias GpImage        = void
    alias GpBitmap       = void
    alias GpBrush        = void
    alias GpSolidFill    = void
    alias GpFontFamily   = void
    alias GpStringFormat = void
    alias GpPath         = void
    alias GpPen          = void
    alias GpMatrix       = void
}

const GdipOk                         = 0
const GdipFillModeAlternate          = 0
const GdipFontStyleRegular           = 0
const GdipUnitPixel                  = 2
const GdipSmoothingModeHighQuality   = 4
const GdipPixelOffsetModeHighQuality = 2
const GdipTextRenderingHintAAGridFit = 3
const GdipLineJoinRound              = 2
const GdipPixelFormat32bppPARGB      = 0x000E200B

struct GdiplusStartupInput
{
    public
    {
        GdiplusVersion:           u32
        DebugEventCallback:       maybe *void
        SuppressBackgroundThread: BOOL
        SuppressExternalCodecs:   BOOL
    }
}

struct GpRectF
{
    public
    {
        x:      f32
        y:      f32
        width:  f32
        height: f32
    }
}

#[Foreign("Gdiplus", callconv: Swag.CallConv.C)]
{
    func GdiplusStartup(token: *u64, input: *const GdiplusStartupInput, output: maybe *void)->GpStatus
    func GdiplusShutdown(token: u64)
}

#[Foreign("Gdiplus", callconv: Swag.CallConv.C), Discardable]
{
    func GdipCreateBitmapFromScan0(width, height, stride: s32, format: s32, scan0: maybe [*] u8, bitmap: *maybe *GpBitmap)->GpStatus
    func GdipDisposeImage(image: *GpImage)->GpStatus
    func GdipGetImageGraphicsContext(image: *GpImage, graphics: *maybe *GpGraphics)->GpStatus
    func GdipDeleteGraphics(graphics: *GpGraphics)->GpStatus
    func GdipSetSmoothingMode(graphics: *GpGraphics, smoothingMode: s32)->GpStatus
    func GdipSetPixelOffsetMode(graphics: *GpGraphics, pixelOffsetMode: s32)->GpStatus
    func GdipSetTextRenderingHint(graphics: *GpGraphics, mode: s32)->GpStatus
    func GdipGraphicsClear(graphics: *GpGraphics, color: u32)->GpStatus
    func GdipCreateFontFamilyFromName(name: LPCWSTR, collection: maybe *void, fontFamily: *maybe *GpFontFamily)->GpStatus
    func GdipDeleteFontFamily(fontFamily: *GpFontFamily)->GpStatus
    func GdipCreateStringFormat(formatAttributes: s32, language: u16, format: *maybe *GpStringFormat)->GpStatus
    func GdipDeleteStringFormat(format: *GpStringFormat)->GpStatus
    func GdipCreatePath(fillMode: s32, path: *maybe *GpPath)->GpStatus
    func GdipDeletePath(path: *GpPath)->GpStatus
    func GdipAddPathString(path: *GpPath, text: LPCWSTR, length: s32, family: *GpFontFamily, style: s32, emSize: f32, layoutRect: *const GpRectF, format: *GpStringFormat)->GpStatus
    func GdipGetPathWorldBounds(path: *GpPath, bounds: *GpRectF, matrix: maybe *GpMatrix, pen: maybe *GpPen)->GpStatus
    func GdipCreatePen1(color: u32, width: f32, unit: s32, pen: *maybe *GpPen)->GpStatus
    func GdipSetPenLineJoin(pen: *GpPen, lineJoin: s32)->GpStatus
    func GdipDeletePen(pen: *GpPen)->GpStatus
    func GdipCreateSolidFill(color: u32, brush: *maybe *GpSolidFill)->GpStatus
    func GdipDeleteBrush(brush: *GpBrush)->GpStatus
    func GdipDrawPath(graphics: *GpGraphics, pen: *GpPen, path: *GpPath)->GpStatus
    func GdipFillPath(graphics: *GpGraphics, brush: *GpBrush, path: *GpPath)->GpStatus
}
