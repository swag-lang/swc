#global export

using Swag

// Selects a shared-mode audio source or the system output mix for capture.
enum WasapiCaptureSource
{
    Microphone         // Reads the default input endpoint.
    OutputLoopback     // Reads the default render endpoint's mixed output.
}

// The two shared-mode audio source formats the audio capture adapter can copy to PCM16.
enum WasapiCaptureSampleFormat
{
    Pcm16       // Interleaved signed 16-bit integer samples.
    Float32     // Interleaved IEEE 32-bit floating-point samples.
}

// Describes the selected endpoint's shared-mode mix format.
struct WasapiCaptureFormat
{
    public sampleRate:   u32     // Frames per second.
    public channels:     u16     // One or two interleaved channels.
    public sampleFormat: WasapiCaptureSampleFormat     // Encoding of each sample.
}

// Borrows one WASAPI capture packet until [[Win32.WasapiCapture.releasePacket]].
struct WasapiCapturePacket
{
    public data:           LPVOID     // Borrowed source bytes, possibly null for a silent packet.
    public frames:         u32        // Number of frames that must be released.
    public flags:          u32        // AUDCLNT_BUFFERFLAGS_* values.
    public devicePosition: u64        // First frame on the device sample clock.
    public timestamp100ns: u64        // First frame on the monotonic QPC clock, in 100 ns units.
}

// Owns a default audio endpoint, shared-mode capture client, and event on one COM thread.
//
// The caller must call `close` on the same thread that opened the device. This low-level wrapper
// returns borrowed source buffers; release each one before requesting another. The packet QPC
// timestamp is expressed by WASAPI in 100-nanosecond units. A device removal returns its native
// HRESULT; a higher-level recorder can mark a gap and reopen the default endpoint.
#[Swag.NoCopy]
struct WasapiCapture
{
    private
    {
        enumerator:    maybe *IMMDeviceEnumerator
        device:        maybe *IMMDevice
        client:        maybe *IAudioClient
        capture:       maybe *IAudioCaptureClient
        event:         HANDLE
        format:        WasapiCaptureFormat
        ownerThread:   DWORD
        pendingFrames: u32
        ownsApartment: bool
        started:       bool
    }
}

impl WasapiCapture
{
    // Opens and starts the selected default source in shared, event-driven mode.
    //
    // Accepts mono or stereo PCM16 and float32 mix formats at 8-192 kHz. The Audio adapter
    // resamples that source rate to a 44.1 or 48 kHz recording queue when needed.
    // Output loopback requires a Windows version with event-driven loopback support (Windows 10
    // version 1703 or later); unsupported systems return the native initialization error.
    func openDefault(source: WasapiCaptureSource = .Microphone)->WasapiCapture fail
    {
        var result: #returntype
        defer #fail result.close()
        result.ownerThread = GetCurrentThreadId()
        let apartment = CoInitializeEx(null, COINIT_MULTITHREADED)
        if apartment != S_OK and apartment != S_FALSE and apartment != RPC_E_CHANGED_MODE
        {
            fail SystemError{"cannot initialize audio source COM apartment", errorID: cast(u64, cast #bit (u32, apartment))}
        }

        result.ownsApartment = apartment == S_OK or apartment == S_FALSE

        let clsid        = CLSID_MMDeviceEnumerator
        let enumeratorId = IID_IMMDeviceEnumerator
        var raw: LPVOID
        var hr           = CoCreateInstance(ref clsid, null, CLSCTX_INPROC_SERVER, ref enumeratorId, ref raw)
        if hr != S_OK
        {
            fail SystemError{"cannot create audio source device enumerator", errorID: cast(u64, cast #bit (u32, hr))}
        }

        result.enumerator = cast(*IMMDeviceEnumerator, unwrap raw)
        let enumerator = result.enumerator
        let flow       = source == .OutputLoopback ? EDATAFLOW_RENDER : EDATAFLOW_CAPTURE
        hr = enumerator.lpVtbl.GetDefaultAudioEndpoint(enumerator, flow, EROLE_MULTIMEDIA, ref result.device)
        if hr != S_OK
        {
            fail SystemError{"cannot find a default audio capture endpoint", errorID: cast(u64, cast #bit (u32, hr))}
        }

        let device   = unwrap result.device
        let clientId = IID_IAudioClient
        raw = null
        hr  = device.lpVtbl.Activate(device, ref clientId, CLSCTX_INPROC_SERVER, null, ref raw)
        if hr != S_OK
        {
            fail SystemError{"cannot activate audio capture client", errorID: cast(u64, cast #bit (u32, hr))}
        }

        result.client = cast(*IAudioClient, unwrap raw)
        let client = result.client
        raw = null
        hr  = client.lpVtbl.GetMixFormat(client, ref raw)
        if hr != S_OK
        {
            fail SystemError{"cannot read audio source mix format", errorID: cast(u64, cast #bit (u32, hr))}
        }

        let mixRaw = raw
        defer CoTaskMemFree(mixRaw)
        let mix = cast(*WAVEFORMATEX, unwrap mixRaw)
        result.format = try classifyWasapiCaptureFormat(mix)
        result.event  = try CreateEventW(null, 0, 0, null)
        let flags = AUDCLNT_STREAMFLAGS_EVENTCALLBACK |
                    (source == .OutputLoopback ? AUDCLNT_STREAMFLAGS_LOOPBACK : 0_u32)
        hr = client.lpVtbl.Initialize(client, AUDCLNT_SHAREMODE_SHARED, flags, 0, 0, mix, null)
        if hr != S_OK
        {
            fail SystemError{"cannot initialize audio source shared stream", errorID: cast(u64, cast #bit (u32, hr))}
        }

        hr = client.lpVtbl.SetEventHandle(client, result.event)
        if hr != S_OK
        {
            fail SystemError{"cannot attach audio source event", errorID: cast(u64, cast #bit (u32, hr))}
        }

        let captureId = IID_IAudioCaptureClient
        raw = null
        hr  = client.lpVtbl.GetService(client, ref captureId, ref raw)
        if hr != S_OK
        {
            fail SystemError{"cannot obtain audio source capture service", errorID: cast(u64, cast #bit (u32, hr))}
        }

        result.capture = cast(*IAudioCaptureClient, unwrap raw)
        hr = client.lpVtbl.Start(client)
        if hr != S_OK
        {
            fail SystemError{"cannot start audio source", errorID: cast(u64, cast #bit (u32, hr))}
        }

        result.started = true
        return result
    }

    // Returns the endpoint's validated sample rate, channel count, and source encoding.
    mtd const mixFormat()->WasapiCaptureFormat => .format

    // Waits up to `timeoutMs` for a capture event; zero only checks the current packet queue.
    mtd wait(timeoutMs: u32)->bool fail
    {
        if GetCurrentThreadId() != .ownerThread
        {
            fail SystemError{"audio source must be pumped on its opening COM thread"}
        }

        if not timeoutMs
        {
            return true
        }

        return try WaitForSingleObject(.event, timeoutMs) == WAIT_OBJECT_0
    }

    // Borrows the next available captured packet, if one exists.
    //
    // `data` may be null when `AUDCLNT_BUFFERFLAGS_SILENT` is set. The caller must call
    // `releasePacket` even for that packet. The stream is not safe to pump concurrently.
    mtd nextPacket(packet: *WasapiCapturePacket)->bool fail
    {
        if GetCurrentThreadId() != .ownerThread or .pendingFrames
        {
            fail SystemError{"release the previous audio source packet on its COM thread"}
        }

        let capture = unwrap .capture
        var available: UINT
        var hr      = capture.lpVtbl.GetNextPacketSize(capture, ref available)
        if hr != S_OK
        {
            fail SystemError{"cannot inspect audio source packet", errorID: cast(u64, cast #bit (u32, hr))}
        }

        if not available
        {
            return false
        }

        var frames:         UINT
        var flags:          DWORD
        var devicePosition: u64
        var timestamp:      u64
        var data:           LPVOID
        hr = capture.lpVtbl.GetBuffer(capture, ref data, ref frames, ref flags, ref devicePosition, ref timestamp)
        if hr != S_OK
        {
            fail SystemError{"cannot read audio source packet", errorID: cast(u64, cast #bit (u32, hr))}
        }

        if not frames
        {
            discard capture.lpVtbl.ReleaseBuffer(capture, 0)
            return false
        }

        .pendingFrames = frames
        deref packet       = WasapiCapturePacket{data, frames, flags, devicePosition, timestamp}
        return true
    }

    // Releases the borrowed capture packet, including a silent or discontinuous one.
    mtd releasePacket() fail
    {
        if GetCurrentThreadId() != .ownerThread or not .pendingFrames
        {
            fail SystemError{"no audio source packet is borrowed on this COM thread"}
        }

        let capture = unwrap .capture
        let hr      = capture.lpVtbl.ReleaseBuffer(capture, .pendingFrames)
        if hr != S_OK
        {
            fail SystemError{"cannot release audio source packet", errorID: cast(u64, cast #bit (u32, hr))}
        }

        .pendingFrames = 0
    }

    // Stops and releases the endpoint, its event and this wrapper's COM apartment reference.
    mtd close()
    {
        if .capture and .pendingFrames
        {
            let capture = .capture
            discard capture.lpVtbl.ReleaseBuffer(capture, .pendingFrames)
            .pendingFrames = 0
        }

        if .client and .started
        {
            let client = .client
            discard client.lpVtbl.Stop(client)
            .started = false
        }

        if .capture
        {
            let capture = .capture
            discard capture.lpVtbl.Release(capture)
            .capture = null
        }

        if .client
        {
            let client = .client
            discard client.lpVtbl.Release(client)
            .client = null
        }

        if .device
        {
            let device = .device
            discard device.lpVtbl.Release(device)
            .device = null
        }

        if .enumerator
        {
            let enumerator = .enumerator
            discard enumerator.lpVtbl.Release(enumerator)
            .enumerator = null
        }

        if .event
        {
            CloseHandle(.event)
            .event = null
        }

        if .ownsApartment
        {
            CoUninitialize()
            .ownsApartment = false
        }
    }
}

// Converts a QPC counter to WASAPI's shared 100-nanosecond timestamp unit.
func wasapiCaptureNow100ns()->u64 fail
{
    var counter:   LARGE_INTEGER
    var frequency: LARGE_INTEGER
    QueryPerformanceCounter(ref counter)
    QueryPerformanceFrequency(ref frequency)
    if counter < 0 or frequency <= 0
    {
        fail SystemError{"cannot read the audio source monotonic clock"}
    }

    let whole           = cast(u64, counter) / cast(u64, frequency)
    let fraction        = cast(u64, counter) % cast(u64, frequency)
    let fractionalTicks = cast(u64, cast(f64, fraction) * 10_000_000.0 / frequency)
    if whole > (Swag.U64.Max - fractionalTicks) / 10_000_000
    {
        fail SystemError{"audio source timestamp overflows 100-nanosecond units"}
    }

    return whole * 10_000_000 + fractionalTicks
}

private func classifyWasapiCaptureFormat(mix: *WAVEFORMATEX)->WasapiCaptureFormat fail
{
    if mix.nChannels < 1 or
       mix.nChannels > 2 or
       mix.nSamplesPerSec < 8_000 or
       mix.nSamplesPerSec > 192_000
    {
        fail SystemError{"audio source mix must be mono or stereo at 8-192 kHz"}
    }

    if mix.nBlockAlign != mix.nChannels * mix.wBitsPerSample / 8
    {
        fail SystemError{"invalid audio source mix frame alignment"}
    }

    if mix.wFormatTag == WAVE_FORMAT_PCM and mix.wBitsPerSample == 16
    {
        return WasapiCaptureFormat{mix.nSamplesPerSec, mix.nChannels, .Pcm16}
    }

    if mix.wFormatTag == WAVE_FORMAT_IEEE_FLOAT and mix.wBitsPerSample == 32
    {
        return WasapiCaptureFormat{mix.nSamplesPerSec, mix.nChannels, .Float32}
    }

    if mix.wFormatTag == WAVE_FORMAT_EXTENSIBLE and mix.cbSize >= 22
    {
        let extended = cast(*WAVEFORMATEXTENSIBLE, cast(*void, mix))
        let isStandardSubtype = extended.SubFormat.Data2 == 0 and
                                extended.SubFormat.Data3 == 0x0010 and
                                extended.SubFormat.Data4[0] == 0x80 and
                                extended.SubFormat.Data4[1] == 0 and
                                extended.SubFormat.Data4[2] == 0 and
                                extended.SubFormat.Data4[3] == 0xAA and
                                extended.SubFormat.Data4[4] == 0 and
                                extended.SubFormat.Data4[5] == 0x38 and
                                extended.SubFormat.Data4[6] == 0x9B and
                                extended.SubFormat.Data4[7] == 0x71
        if not isStandardSubtype
        {
            fail SystemError{"unsupported audio source extensible sample subtype"}
        }

        if extended.SubFormat.Data1 == 1 and
           mix.wBitsPerSample == 16 and
           extended.wValidBitsPerSample == 16
        {
            return WasapiCaptureFormat{mix.nSamplesPerSec, mix.nChannels, .Pcm16}
        }

        if extended.SubFormat.Data1 == 3 and
           mix.wBitsPerSample == 32 and
           extended.wValidBitsPerSample == 32
        {
            return WasapiCaptureFormat{mix.nSamplesPerSec, mix.nChannels, .Float32}
        }

        fail SystemError{"unsupported audio source extensible sample precision"}
    }

    fail SystemError{"unsupported audio source mix format"}
}
