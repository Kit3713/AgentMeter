using System.Diagnostics;
using AgentMeter.WindowsOutside;

namespace AgentMeter.PowerToys;

// One cached CLI stream across the detail page and every subscribed Dock band.
// A scope change cancels the old stream before the next one can launch.
internal sealed class MeterFeed : IDisposable
{
    internal delegate Task Source(Options options, Func<Reading, Task> send, CancellationToken token);
    private readonly Source _source;
    private readonly Func<Options, Reading, Task> _show;
    private readonly object _gate = new();
    private readonly SemaphoreSlim _single = new(1);
    private CancellationTokenSource? _current;
    private bool _disposed;

    internal MeterFeed(Func<Options, Reading, Task> show, Source? source = null)
    {
        _show = show;
        _source = source ?? StreamReader;
    }

    internal Task Restart(Options? options)
    {
        lock (_gate)
        {
            if (_disposed) return Task.CompletedTask;
            _current?.Cancel();
            _current = null;
            if (options is null) return Task.CompletedTask;
            var session = _current = new CancellationTokenSource();
            return Task.Run(() => Run(options, session));
        }
    }

    private async Task Run(Options options, CancellationTokenSource session)
    {
        var token = session.Token;
        async Task Send(Reading frame)
        {
            token.ThrowIfCancellationRequested();
            if (frame.Expires <= Now()) frame = frame.Expired;
            await _show(options, frame);
        }
        try
        {
            await _single.WaitAsync(token);
            try
            {
                if (!options.Valid)
                {
                    await Send(Reading.Empty("unavailable", "Check the AgentMeter extension settings"));
                    return;
                }
                await Send(Reading.Checking);
                while (true)
                {
                    token.ThrowIfCancellationRequested();
                    try
                    {
                        await _source(options, Send, token);
                    }
                    catch (Exception) when (!token.IsCancellationRequested)
                    {
                        // A broken reader must not leave an old value on the Dock.
                        // Do not surface raw CLI, exception or filesystem text.
                    }
                    await Send(Reading.Unavailable);
                    await Task.Delay(TimeSpan.FromSeconds(60), token);
                }
            }
            finally { _single.Release(); }
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested) { }
        catch (Exception) when (token.IsCancellationRequested) { }
        finally
        {
            lock (_gate)
            {
                if (ReferenceEquals(_current, session)) _current = null;
                session.Dispose();
            }
        }
    }

    public void Dispose()
    {
        lock (_gate)
        {
            _disposed = true;
            _current?.Cancel();
            _current = null;
        }
    }

    private static long Now() => DateTimeOffset.UtcNow.ToUnixTimeSeconds();

    private static async Task StreamReader(Options options, Func<Reading, Task> send, CancellationToken token)
    {
        using var process = new Process { StartInfo = PackagedCli.StartInfo(options.Arguments()) };
        token.ThrowIfCancellationRequested();
        if (!process.Start()) throw new InvalidOperationException();
        void Stop()
        {
            // Only the dedicated child started above. No trees, agents, or desktop processes.
            try { if (!process.HasExited) process.Kill(); }
            catch (InvalidOperationException) { }
            catch (System.ComponentModel.Win32Exception) { }
        }
        using var ending = token.Register(Stop);
        try
        {
            process.StandardInput.Close();
            var stderr = PackagedCli.DiscardErrors(process, token);
            try { await Pump(process.StandardOutput.BaseStream, options, send, Now, token); }
            finally
            {
                Stop();
                await process.WaitForExitAsync().WaitAsync(TimeSpan.FromSeconds(3));
                await stderr.WaitAsync(TimeSpan.FromSeconds(2));
            }
        }
        finally { Stop(); }
    }

    // The meter emits <= 16 KiB per line. A missing newline must not grow memory.
    internal static async Task Pump(Stream input, Options options, Func<Reading, Task> send,
                                    Func<long> clock, CancellationToken token)
    {
        byte[] buffer = new byte[16386]; // UTF-8 bytes plus CRLF
        int length = 0;
        Reading? visible = null;
        while (true)
        {
            token.ThrowIfCancellationRequested();
            int lf = Array.IndexOf(buffer, (byte)'\n', 0, length);
            if (lf < 0)
            {
                if (length == buffer.Length) throw new InvalidDataException();
                using var timeout = CancellationTokenSource.CreateLinkedTokenSource(token);
                timeout.CancelAfter(TimeSpan.FromSeconds(options.Seconds + 10));
                var read = input.ReadAsync(buffer.AsMemory(length), timeout.Token).AsTask();
                if (visible?.Expires is long expires)
                {
                    long remaining = expires - clock();
                    if (remaining <= options.Seconds + 10)
                    {
                        var deadline = Task.Delay(TimeSpan.FromSeconds(Math.Max(0, remaining)), timeout.Token);
                        if (await Task.WhenAny(read, deadline) == deadline)
                        {
                            token.ThrowIfCancellationRequested();
                            visible = visible.Expired;
                            await send(visible);
                        }
                    }
                }
                int count = await read.WaitAsync(timeout.Token);
                timeout.Cancel();
                if (count == 0)
                {
                    if (length != 0) throw new InvalidDataException();
                    return;
                }
                length += count;
                continue;
            }
            int end = lf > 0 && buffer[lf-1] == '\r' ? lf-1 : lf;
            visible = Reading.Parse(buffer.AsMemory(0, end), options, clock());
            await send(visible);
            length -= lf+1;
            Buffer.BlockCopy(buffer, lf+1, buffer, 0, length);
        }
    }
}
