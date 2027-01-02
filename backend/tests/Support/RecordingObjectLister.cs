using Blacksmith.Application.DTOs;
using Blacksmith.Application.Interfaces;

namespace Blacksmith.TestSupport;

public sealed class RecordingObjectLister : ICloudStorageObjectLister
{
    public int Calls { get; private set; }
    public StorageObjectTarget? Target { get; private set; }
    public string? Prefix { get; private set; }
    public int PageSize { get; private set; }
    public string? RawToken { get; private set; }
    public CancellationToken Token { get; private set; }
    public Queue<CloudStorageObjectPage> Pages { get; } = new();
    public Func<CancellationToken, Task>? BeforeReturn { get; set; }
    public async Task<CloudStorageObjectPage> ListAsync(StorageObjectTarget target, string prefix, int pageSize,
        string? providerPageToken, CancellationToken ct)
    {
        Calls++; Target = target; Prefix = prefix; PageSize = pageSize; RawToken = providerPageToken; Token = ct;
        if (BeforeReturn is not null) await BeforeReturn(ct);
        ct.ThrowIfCancellationRequested();
        return Pages.Count == 0 ? new([], null) : Pages.Dequeue();
    }
}
