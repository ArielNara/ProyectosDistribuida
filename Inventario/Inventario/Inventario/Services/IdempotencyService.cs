using Microsoft.Data.SqlClient;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace Inventario.Api.Services
{
    public record IdempotencyResult(
        int StatusCode,
        string ResponseJson,
        bool IsReplay);

    /// <summary>
    /// Servicio de idempotencia respaldado por dbo.SolicitudesProcesadas.
    /// Garantiza que reintentos con el mismo header Idempotency-Key devuelvan
    /// la respuesta original sin duplicar filas en SQL Server.
    /// </summary>
    public class IdempotencyService
    {
        private const byte EstadoEnProceso = 0;
        private const byte EstadoCompletado = 1;
        private const byte EstadoFallido = 2;

        private static readonly JsonSerializerOptions JsonOptions = new(JsonSerializerDefaults.Web);
        private readonly string _connectionString;

        public IdempotencyService(IConfiguration configuration)
        {
            _connectionString = configuration.GetConnectionString("InventarioConnection")
                ?? throw new InvalidOperationException("No se encontró ConnectionStrings:InventarioConnection.");
        }

        public async Task<IdempotencyResult> ExecuteAsync(
            string? rawKey,
            string endpoint,
            object requestPayload,
            Func<Task<(int StatusCode, object Body)>> action,
            CancellationToken cancellationToken = default)
        {
            if (string.IsNullOrWhiteSpace(rawKey))
            {
                var (status, body) = await action();
                return new IdempotencyResult(status, JsonSerializer.Serialize(body, JsonOptions), false);
            }

            string key = rawKey.Trim();
            if (key.Length > 100)
            {
                key = key[..100];
            }

            string requestHash = ComputeSha256(requestPayload);
            bool acquired = await TryReserveKeyAsync(key, endpoint, requestHash, cancellationToken);

            if (!acquired)
            {
                var replay = await ResolveExistingKeyAsync(key, requestHash, cancellationToken);
                if (replay != null)
                {
                    return replay;
                }
            }

            try
            {
                var (statusCode, body) = await action();
                string responseJson = JsonSerializer.Serialize(body, JsonOptions);

                await CompleteKeyAsync(key, statusCode, responseJson, cancellationToken);
                return new IdempotencyResult(statusCode, responseJson, false);
            }
            catch (Exception ex)
            {
                await MarkFailedAsync(key, ex.Message, CancellationToken.None);
                throw;
            }
        }

        private async Task<bool> TryReserveKeyAsync(
            string key,
            string endpoint,
            string requestHash,
            CancellationToken cancellationToken)
        {
            await using var conn = new SqlConnection(_connectionString);
            await conn.OpenAsync(cancellationToken);

            const string sql = @"
                INSERT INTO dbo.SolicitudesProcesadas
                    (IdempotencyKey, Endpoint, RequestHash, StatusCode, ResponseBody, EstadoProcesamiento, FechaCreacion)
                VALUES
                    (@Key, @Endpoint, @Hash, 0, NULL, 0, SYSUTCDATETIME());";

            await using var cmd = new SqlCommand(sql, conn);
            cmd.Parameters.AddWithValue("@Key", key);
            cmd.Parameters.AddWithValue("@Endpoint", endpoint.Length > 100 ? endpoint[..100] : endpoint);
            cmd.Parameters.AddWithValue("@Hash", requestHash);

            try
            {
                await cmd.ExecuteNonQueryAsync(cancellationToken);
                return true;
            }
            catch (SqlException ex) when (ex.Number == 2627 || ex.Number == 2601)
            {
                return false;
            }
        }

        private async Task<IdempotencyResult?> ResolveExistingKeyAsync(
            string key,
            string requestHash,
            CancellationToken cancellationToken)
        {
            for (int waitAttempt = 0; waitAttempt < 8; waitAttempt++)
            {
                await using var conn = new SqlConnection(_connectionString);
                await conn.OpenAsync(cancellationToken);

                const string selectSql = @"
                    SELECT RequestHash, StatusCode, ResponseBody, EstadoProcesamiento
                    FROM dbo.SolicitudesProcesadas
                    WHERE IdempotencyKey = @Key;";

                await using var cmd = new SqlCommand(selectSql, conn);
                cmd.Parameters.AddWithValue("@Key", key);

                await using var reader = await cmd.ExecuteReaderAsync(cancellationToken);
                if (!await reader.ReadAsync(cancellationToken))
                {
                    return null;
                }

                string storedHash = reader.GetString(0).Trim();
                int storedStatus = reader.GetInt32(1);
                string? storedBody = reader.IsDBNull(2) ? null : reader.GetString(2);
                byte estado = reader.GetByte(3);

                if (estado == EstadoCompletado)
                {
                    if (!string.Equals(storedHash, requestHash, StringComparison.OrdinalIgnoreCase))
                    {
                        var conflictJson = JsonSerializer.Serialize(new
                        {
                            error = "IdempotencyKeyConflict",
                            mensaje = "La misma Idempotency-Key fue reutilizada con un payload diferente."
                        }, JsonOptions);
                        return new IdempotencyResult(StatusCodes.Status409Conflict, conflictJson, true);
                    }

                    return new IdempotencyResult(
                        storedStatus,
                        storedBody ?? "{}",
                        true);
                }

                if (estado == EstadoFallido)
                {
                    await reader.CloseAsync();
                    const string reclaimSql = @"
                        UPDATE dbo.SolicitudesProcesadas
                        SET RequestHash = @Hash,
                            StatusCode = 0,
                            ResponseBody = NULL,
                            EstadoProcesamiento = 0,
                            FechaCreacion = SYSUTCDATETIME()
                        WHERE IdempotencyKey = @Key AND EstadoProcesamiento = 2;";

                    await using var reclaimCmd = new SqlCommand(reclaimSql, conn);
                    reclaimCmd.Parameters.AddWithValue("@Key", key);
                    reclaimCmd.Parameters.AddWithValue("@Hash", requestHash);

                    int updated = await reclaimCmd.ExecuteNonQueryAsync(cancellationToken);
                    if (updated > 0)
                    {
                        return null;
                    }
                }

                await Task.Delay(75, cancellationToken);
            }

            var inProgressJson = JsonSerializer.Serialize(new
            {
                error = "IdempotencyInProgress",
                mensaje = "Ya existe una solicitud en proceso con esta Idempotency-Key. Reintente en unos instantes."
            }, JsonOptions);

            return new IdempotencyResult(StatusCodes.Status409Conflict, inProgressJson, true);
        }

        private async Task CompleteKeyAsync(
            string key,
            int statusCode,
            string responseJson,
            CancellationToken cancellationToken)
        {
            await SqlRetryHelper.ExecuteWithRetryAsync(async () =>
            {
                await using var conn = new SqlConnection(_connectionString);
                await conn.OpenAsync(cancellationToken);

                const string sql = @"
                    UPDATE dbo.SolicitudesProcesadas
                    SET StatusCode = @StatusCode,
                        ResponseBody = @ResponseBody,
                        EstadoProcesamiento = @Estado
                    WHERE IdempotencyKey = @Key;";

                await using var cmd = new SqlCommand(sql, conn);
                cmd.Parameters.AddWithValue("@StatusCode", statusCode);
                cmd.Parameters.AddWithValue("@ResponseBody", responseJson);
                cmd.Parameters.AddWithValue("@Estado", EstadoCompletado);
                cmd.Parameters.AddWithValue("@Key", key);

                await cmd.ExecuteNonQueryAsync(cancellationToken);
            }, cancellationToken: cancellationToken);
        }

        private async Task MarkFailedAsync(string key, string errorMessage, CancellationToken cancellationToken)
        {
            try
            {
                await using var conn = new SqlConnection(_connectionString);
                await conn.OpenAsync(cancellationToken);

                const string sql = @"
                    UPDATE dbo.SolicitudesProcesadas
                    SET StatusCode = 500,
                        ResponseBody = @Error,
                        EstadoProcesamiento = @Estado
                    WHERE IdempotencyKey = @Key AND EstadoProcesamiento = 0;";

                await using var cmd = new SqlCommand(sql, conn);
                cmd.Parameters.AddWithValue("@Error", errorMessage);
                cmd.Parameters.AddWithValue("@Estado", EstadoFallido);
                cmd.Parameters.AddWithValue("@Key", key);

                await cmd.ExecuteNonQueryAsync(cancellationToken);
            }
            catch
            {
                // Mejor esfuerzo: no ocultar la excepción original
            }
        }

        private static string ComputeSha256(object payload)
        {
            string json = JsonSerializer.Serialize(payload, JsonOptions);
            byte[] bytes = SHA256.HashData(Encoding.UTF8.GetBytes(json));
            return Convert.ToHexString(bytes);
        }
    }
}
