#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Linux
#global private

using Swag

func assertZeroProcessStream(stream: string)
{
    Swag.require(stream.count == 131072)
    for byte in stream
    {
        Swag.require(byte == 0)
    }
}

// Waiting drains both pipes, including when each stream exceeds its kernel pipe capacity.
#test
{
    let info = Env.StartInfo{
        fileName: "/bin/sh",
        arguments: ["-c", "dd if=/dev/zero bs=131072 count=1 2>/dev/null; dd if=/dev/zero bs=131072 count=1 1>&2 2>/dev/null"],
        standardOutput: .Pipe,
        standardError: .Pipe}

    let process = expect Env.runProcess(info)
    Swag.require(process.exitCode() == 0)
    assertZeroProcessStream(process.standardOutput())
    assertZeroProcessStream(process.standardError())
}

// Direct pipe reads return EOF without populating the captured-output buffer.
#test
{
    let payload = "direct-pipe-data"
    var process = expect Env.startProcess(Env.StartInfo{
        fileName: "/bin/cat",
        standardInput: .Pipe,
        standardOutput: .Pipe})

    let written = expect process.writeStandardInputAvailable(payload)
    Swag.require(written == payload.count)
    process.closeStandardInput()

    var output: String
    var ended = false
    var bytes:  [64] u8
    for _ in 5000 where not ended
    {
        let count = expect process.readStandardOutputAvailable(bytes, ref ended)
        output.append(cast(string, bytes[until count]))
        if not count and not ended
        {
            Threading.Thread.sleep(Time.Duration.fromMilliseconds(1))
        }
    }

    Swag.require(ended)
    Swag.require(output == payload)
    Swag.require(expect process.waitForExit() == 0)
    Swag.require(process.standardOutput().count == 0)
}
