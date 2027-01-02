using System.Diagnostics;
using AgentMeter.PowerToys;
using AgentMeter.WindowsOutside;

namespace AgentMeter.WindowsOutside;

internal static class Snapshot
{
    // At most one packaged CLI child, including simultaneous pins. No watch,
    // retries, discovery, profile override, shell or background sampling.
    private static readonly SemaphoreSlim Serial = new(1, 1);

    internal static async Task<Reading> ReadAsync(Options options, CancellationToken cancellation)
    {
        using var budget = CancellationTokenSource.CreateLinkedTokenSource(cancellation);
        budget.CancelAfter(TimeSpan.FromSeconds(5));
        var token = budget.Token;
        await Serial.WaitAsync(token).ConfigureAwait(false);
        try
        {
            var info = PackagedCli.StartInfo(options.SnapshotArguments());
            using var child = new Process { StartInfo = info };
            token.ThrowIfCancellationRequested();
            if (!child.Start()) return Reading.Unavailable;
            using var abort = token.Register(() => StopReader(child));
            child.StandardInput.Close();
            var errors = PackagedCli.DiscardErrors(child, token);
            try
            {
                byte[] bytes = await PayloadAsync(child.StandardOutput.BaseStream, token).ConfigureAwait(false);
                await child.WaitForExitAsync(token).ConfigureAwait(false);
                token.ThrowIfCancellationRequested();
                return child.ExitCode == 0
                    ? Reading.Parse(bytes, options, DateTimeOffset.UtcNow.ToUnixTimeSeconds())
                    : Reading.Unavailable;
            }
            finally
            {
                StopReader(child);
                try { await errors.WaitAsync(token).ConfigureAwait(false); } catch (Exception) { }
            }
        }
        finally { Serial.Release(); }
    }

    internal static async Task<byte[]> PayloadAsync(Stream stream, CancellationToken token)
    {
        var data = new byte[16_385];
        int n = await stream.ReadAtLeastAsync(data, data.Length, throwOnEndOfStream: false, cancellationToken: token)
            .ConfigureAwait(false);
        if (n is 0 or > 16_384) throw new InvalidDataException();
        return data[..n];
    }

    private static void StopReader(Process child)
    {
        // Only the disposable read started by this request can time out.
        try { if (!child.HasExited) child.Kill(entireProcessTree: false); } catch (Exception) { }
    }
}
