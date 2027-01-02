using System.Buffers.Binary;
using System.Security.Cryptography;

namespace Blacksmith.Infrastructure.Repositories;

internal static class ResourceLifecycleLockKey
{
    // Preserve the existing byte order and key space exactly, including absent resource rows.
    internal static long For(Guid id) => BinaryPrimitives.ReadInt64LittleEndian(SHA256.HashData(id.ToByteArray()));
}
