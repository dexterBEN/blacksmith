using System.Data;
using Blacksmith.Application.Exceptions;
using Blacksmith.Application.Interfaces;
using Microsoft.Extensions.Logging;
using Npgsql;

namespace Blacksmith.Infrastructure.Repositories;

/// Singleton per API process. Dedicated bounded pool avoids consuming the EF/lifecycle pool during I/O.
public sealed class NpgsqlStorageObjectAdmission : IStorageObjectAdmission, IAsyncDisposable
{
    private readonly SemaphoreSlim _slots;
    private readonly Lazy<string> _connectionString;
    private readonly ILogger<NpgsqlStorageObjectAdmission> _logger;

    public NpgsqlStorageObjectAdmission(string? connectionString, StorageObjectAccessLimits limits,
        ILogger<NpgsqlStorageObjectAdmission> logger)
    {
        _logger = logger;
        _slots = new(limits.MaxConcurrentOperations);
        _connectionString = new(() => {
            var connection = new NpgsqlConnectionStringBuilder(connectionString) {
                ApplicationName = $"Blacksmith.ObjectAccess.{Guid.NewGuid():N}", Pooling = true,
                MinPoolSize = 0, MaxPoolSize = limits.MaxConcurrentOperations,
                Multiplexing = false, Enlist = false, NoResetOnClose = false
            };
            // Npgsql 8 ClearPool targets connection-string pools, not standalone NpgsqlDataSource pools.
            return connection.ConnectionString;
        });
    }

    public async ValueTask<IStorageObjectLease> AcquireAsync(Guid resourceId, CancellationToken ct)
    {
        await _slots.WaitAsync(ct);
        NpgsqlConnection? connection = null;
        try
        {
            connection = new NpgsqlConnection(_connectionString.Value);
            await connection.OpenAsync(ct);
            var key = ResourceLifecycleLockKey.For(resourceId);
            await using var command = new NpgsqlCommand("SELECT pg_advisory_lock_shared($1)", connection);
            command.Parameters.AddWithValue(key);
            await command.ExecuteNonQueryAsync(ct);
            ct.ThrowIfCancellationRequested();
            return new Lease(connection, key, resourceId, _slots, _logger);
        }
        catch
        {
            // Acquisition may have reached PostgreSQL even if its reply was lost/cancelled.
            try
            {
                if (connection is not null)
                    try { NpgsqlConnection.ClearPool(connection); }
                    finally { await connection.DisposeAsync(); }
            }
            finally { _slots.Release(); }
            throw;
        }
    }

    public ValueTask DisposeAsync()
    {
        if (_connectionString.IsValueCreated)
        {
            using var pool = new NpgsqlConnection(_connectionString.Value);
            NpgsqlConnection.ClearPool(pool);
        }
        _slots.Dispose();
        return ValueTask.CompletedTask;
    }

    private sealed class Lease : IStorageObjectLease
    {
        private readonly NpgsqlConnection _connection;
        private readonly long _key;
        private readonly Guid _resourceId;
        private readonly SemaphoreSlim _slots;
        private readonly ILogger _logger;
        private readonly CancellationTokenSource _lost = new(), _stop = new();
        private readonly Task _monitor;
        private int _disposed;
        public CancellationToken Lost => _lost.Token;

        public Lease(NpgsqlConnection connection, long key, Guid resourceId, SemaphoreSlim slots, ILogger logger)
        {
            _connection = connection; _key = key; _resourceId = resourceId; _slots = slots; _logger = logger;
            _monitor = MonitorAsync();
        }

        private async Task MonitorAsync()
        {
            using var timer = new PeriodicTimer(TimeSpan.FromSeconds(1));
            try
            {
                while (await timer.WaitForNextTickAsync(_stop.Token))
                {
                    await using var heartbeat = new NpgsqlCommand("SELECT 1", _connection) { CommandTimeout = 2 };
                    await heartbeat.ExecuteScalarAsync(_stop.Token);
                }
            }
            catch (Exception) when (_stop.IsCancellationRequested) { }
            catch (Exception)
            {
                _logger.LogWarning("Object admission connection lost for Resource {ResourceId}", _resourceId);
                try { _lost.Cancel(); }
                catch (AggregateException)
                { _logger.LogWarning("Object cancellation callback failed for Resource {ResourceId}", _resourceId); }
            }
        }

        public async ValueTask DisposeAsync()
        {
            if (Interlocked.Exchange(ref _disposed, 1) != 0) return;
            _stop.Cancel();
            await _monitor; // No concurrent heartbeat and unlock commands on the dedicated session.
            var released = false;
            try
            {
                if (!_lost.IsCancellationRequested && _connection.State == ConnectionState.Open)
                {
                    // Cleanup must run independently of an already cancelled request/operation token.
                    using var cleanup = new CancellationTokenSource(TimeSpan.FromSeconds(3));
                    await using var unlock = new NpgsqlCommand("SELECT pg_advisory_unlock_shared($1)", _connection) { CommandTimeout = 2 };
                    unlock.Parameters.AddWithValue(_key);
                    released = await unlock.ExecuteScalarAsync(cleanup.Token) is true;
                }
            }
            catch (Exception) { /* Discard the session below rather than return an uncertain lock to the pool. */ }
            finally
            {
                try
                {
                    try { if (!released) NpgsqlConnection.ClearPool(_connection); }
                    finally { await _connection.DisposeAsync(); }
                }
                finally { _slots.Release(); _stop.Dispose(); _lost.Dispose(); }
            }
            if (!released)
            {
                _logger.LogWarning("Object admission release unconfirmed for Resource {ResourceId}; pool cleared", _resourceId);
                throw new ResourceConflictException("object_access_lost", "Object access coordination was lost.", 503);
            }
        }
    }
}
