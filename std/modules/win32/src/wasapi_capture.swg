#global #[Swag.StrictSafety]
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
        #[Swag.Owns]
        enumerator: maybe *IMMDeviceEnumerator
        #[Swag.Owns]
        device: maybe *IMMDevice
        #[Swag.Owns]
        client: maybe *IAudioClient
        #[Swag.Owns]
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
        result.ownerThread = currentThread()
        let apartment = initializeApartment()
        if apartment != S_OK and apartment != S_FALSE and apartment != RPC_E_CHANGED_MODE
        {
            fail SystemError{"cannot initialize audio source COM apartment", errorID: cast(u64, cast #bit (u32, apartment))}
        }

        result.ownsApartment = apartment == S_OK or apartment == S_FALSE

        result.enumerator = try createEnumerator()
        result.device     = try defaultEndpoint(result.enumerator, source)
        result.client     = try activateClient(result.device)
        result.event      = try createEvent()
        result.format     = try initializeClient(result.client, source)
        result.capture    = try startClient(result.client, result.event)
        result.started    = true
        return result
    }

    // Returns the endpoint's validated sample rate, channel count, and source encoding.
    mtd const mixFormat()->WasapiCaptureFormat => .format

    // Waits up to `timeoutMs` for a capture event; zero only checks the current packet queue.
    mtd wait(timeoutMs: u32)->bool fail
    {
        if currentThread() != .ownerThread
        {
            fail SystemError{"audio source must be pumped on its opening COM thread"}
        }

        if not timeoutMs
        {
            return true
        }

        return try waitEvent(.event, timeoutMs)
    }

    // Borrows the next available captured packet, if one exists.
    //
    // `data` may be null when `AUDCLNT_BUFFERFLAGS_SILENT` is set. The caller must call
    // `releasePacket` even for that packet. The stream is not safe to pump concurrently.
    mtd nextPacket(packet: *WasapiCapturePacket)->bool fail
    {
        if currentThread() != .ownerThread or .pendingFrames
        {
            fail SystemError{"release the previous audio source packet on its COM thread"}
        }

        let capture = unwrap .capture
        var available: UINT
        var hr      = nextPacketSize(capture, ref available)
        if hr != S_OK
        {
            fail SystemError{"cannot inspect audio source packet", errorID: cast(u64, cast #bit (u32, hr))}
        }

        if not available
        {
            return false
        }

        var next: WasapiCapturePacket
        hr = borrowBuffer(capture, ref next)
        if hr != S_OK
        {
            fail SystemError{"cannot read audio source packet", errorID: cast(u64, cast #bit (u32, hr))}
        }

        if not next.frames
        {
            discard releaseBuffer(capture, 0)
            return false
        }

        .pendingFrames = next.frames
        deref packet   = next
        return true
    }

    // Releases the borrowed capture packet, including a silent or discontinuous one.
    mtd releasePacket() fail
    {
        if currentThread() != .ownerThread or not .pendingFrames
        {
            fail SystemError{"no audio source packet is borrowed on this COM thread"}
        }

        let hr = releaseBuffer(unwrap .capture, .pendingFrames)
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
            discard releaseBuffer(.capture, .pendingFrames)
            .pendingFrames = 0
        }

        if .client and .started
        {
            stopClient(.client)
            .started = false
        }

        releaseObject(ref .capture)
        releaseObject(ref .client)
        releaseObject(ref .device)
        releaseObject(ref .enumerator)
        if .event
        {
            closeEvent(.event)
            .event = null
        }

        if .ownsApartment
        {
            uninitializeApartment()
            .ownsApartment = false
        }
    }

    // Releases what `close` did not. The thread is the one of `close`.
    mtd opDrop()
    {
        .close()
    }
}

private
{
    const ApartmentText = "Only the apartment of the calling thread changes: each success is ended once, by 'close', on the same thread"
    const ObjectText    = "A COM object calls the functions of its own table, as its interface declares them, and writes one value at each address"

    #[Swag.Trusted(ApartmentText)]
    {
        func initializeApartment()->HRESULT => CoInitializeEx(null, COINIT_MULTITHREADED)
        func uninitializeApartment() { CoUninitialize() }
    }

    #[Swag.Trusted("The event is the one that 'openDefault' made, which stays open until 'close'")]
    {
        func waitEvent(event: HANDLE, timeoutMs: u32)->bool fail => try WaitForSingleObject(event, timeoutMs) == WAIT_OBJECT_0

        func closeEvent(event: HANDLE)
        {
            CloseHandle(event)
        }
    }

    #[Swag.Trusted("The event has no name and no attributes, so the system reads nothing of the caller")]
    func createEvent()->HANDLE fail
        where result from nothing => try CreateEventW(null, 0, 0, null)

    #[Swag.Trusted("The system only gives a number")]
    func currentThread()->DWORD => GetCurrentThreadId()

    #[Swag.Trusted("The system writes one number at each address")]
    func readClock(counter, frequency: *LARGE_INTEGER)
    {
        QueryPerformanceCounter(counter)
        QueryPerformanceFrequency(frequency)
    }

    func failOn(hr: HRESULT, message: string) fail
    {
        if hr != S_OK
        {
            fail SystemError{message, errorID: cast(u64, cast #bit (u32, hr))}
        }
    }

    #[Swag.Trusted("The system makes an object of the interface that the identifier names")]
    func createEnumerator()->*IMMDeviceEnumerator fail
        where result from nothing
    {
        let clsid = CLSID_MMDeviceEnumerator
        let iid   = IID_IMMDeviceEnumerator
        var raw: LPVOID
        try failOn(CoCreateInstance(ref clsid, null, CLSCTX_INPROC_SERVER, ref iid, ref raw), "cannot create audio source device enumerator")
        return cast(*IMMDeviceEnumerator, unwrap raw)
    }

    #[Swag.Trusted(ObjectText)]
    func defaultEndpoint(enumerator: *IMMDeviceEnumerator, source: WasapiCaptureSource)->*IMMDevice fail
        where result from nothing
    {
        let flow = source == .OutputLoopback ? EDATAFLOW_RENDER : EDATAFLOW_CAPTURE
        var device: maybe *IMMDevice
        try failOn(enumerator.lpVtbl.GetDefaultAudioEndpoint(enumerator, flow, EROLE_MULTIMEDIA, ref device), "cannot find a default audio capture endpoint")
        return unwrap device
    }

    #[Swag.Trusted("The device makes an object of the interface that the identifier names")]
    func activateClient(device: *IMMDevice)->*IAudioClient fail
        where result from nothing
    {
        let iid = IID_IAudioClient
        var raw: LPVOID
        try failOn(device.lpVtbl.Activate(device, ref iid, CLSCTX_INPROC_SERVER, null, ref raw), "cannot activate audio capture client")
        return cast(*IAudioClient, unwrap raw)
    }

    // Initializes the client with the mix format of its endpoint, and returns this format.
    #[Swag.Trusted("'GetMixFormat' gives a whole format, which stays until 'CoTaskMemFree', and 'Initialize' copies it")]
    func initializeClient(client: *IAudioClient, source: WasapiCaptureSource)->WasapiCaptureFormat fail
    {
        var raw: LPVOID
        try failOn(client.lpVtbl.GetMixFormat(client, ref raw), "cannot read audio source mix format")
        let mixRaw = raw
        defer CoTaskMemFree(mixRaw)
        let mix    = cast(*WAVEFORMATEX, unwrap mixRaw)
        let format = try classifyWasapiCaptureFormat(mix)
        let flags  = AUDCLNT_STREAMFLAGS_EVENTCALLBACK |
                     (source == .OutputLoopback ? AUDCLNT_STREAMFLAGS_LOOPBACK : 0_u32)
        try failOn(client.lpVtbl.Initialize(client, AUDCLNT_SHAREMODE_SHARED, flags, 0, 0, mix, null), "cannot initialize audio source shared stream")
        return format
    }

    // Starts a client that signals `event`, and returns its capture service.
    #[Swag.Trusted("The client makes an object of the interface that the identifier names, and 'close' stops it before it closes the event")]
    func startClient(client: *IAudioClient, event: HANDLE)->*IAudioCaptureClient fail
        where result from nothing
    {
        try failOn(client.lpVtbl.SetEventHandle(client, event), "cannot attach audio source event")
        let iid = IID_IAudioCaptureClient
        var raw: LPVOID
        try failOn(client.lpVtbl.GetService(client, ref iid, ref raw), "cannot obtain audio source capture service")
        var capture: maybe *IAudioCaptureClient = cast(*IAudioCaptureClient, unwrap raw)
        defer #fail releaseObject(ref capture)
        try failOn(client.lpVtbl.Start(client), "cannot start audio source")
        return unwrap capture
    }

    #[Swag.Trusted(ObjectText)]
    {
        func stopClient(client: *IAudioClient)
        {
            discard client.lpVtbl.Stop(client)
        }

        func nextPacketSize(capture: *IAudioCaptureClient, available: *UINT)->HRESULT
            => capture.lpVtbl.GetNextPacketSize(capture, available)

        func borrowBuffer(capture: *IAudioCaptureClient, packet: *WasapiCapturePacket)->HRESULT
            => capture.lpVtbl.GetBuffer(capture, ref packet.data, ref packet.frames, ref packet.flags, ref packet.devicePosition, ref packet.timestamp100ns)

        func releaseBuffer(capture: *IAudioCaptureClient, frames: u32)->HRESULT
            => capture.lpVtbl.ReleaseBuffer(capture, frames)
    }

    // Gives back the reference that a field has.
    #[Swag.Trusted("The field has one reference to its object, and forgets it here")]
    func releaseObject!{T}(object: *maybe *T)
    {
        if let shown = deref object
        {
            deref object = null
            discard shown.lpVtbl.Release(shown)
        }
    }
}

// Converts a QPC counter to WASAPI's shared 100-nanosecond timestamp unit.
func wasapiCaptureNow100ns()->u64 fail
{
    var counter:   LARGE_INTEGER
    var frequency: LARGE_INTEGER
    readClock(ref counter, ref frequency)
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

private func classifyWasapiCaptureFormat(mix: *const WAVEFORMATEX)->WasapiCaptureFormat fail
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
        let extended = extendedFormat(mix)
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

// Returns the whole of a format whose first part says that at least 22 bytes follow it.
#[Swag.Trusted("The caller has read a 'cbSize' of 22 or more, which is what the extension adds to the first part")]
private func extendedFormat(mix: *const WAVEFORMATEX)->*const WAVEFORMATEXTENSIBLE
{
    return cast(*const WAVEFORMATEXTENSIBLE, cast(*const void, mix))
}
