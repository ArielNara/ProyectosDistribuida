using Microsoft.Data.SqlClient;

namespace Inventario.Api.Services
{
    /// <summary>
    /// Helper de resiliencia SQL con reintentos exponenciales + jitter para deadlocks (error 1205).
    /// </summary>
    public static class SqlRetryHelper
    {
        public const int DeadlockErrorNumber = 1205;

        public static SqlException? FindSqlException(Exception? ex)
        {
            while (ex != null)
            {
                if (ex is SqlException sqlEx)
                {
                    return sqlEx;
                }
                ex = ex.InnerException;
            }
            return null;
        }

        public static async Task<T> ExecuteWithRetryAsync<T>(
            Func<Task<T>> operation,
            int maxRetries = 3,
            int baseDelayMs = 100,
            CancellationToken cancellationToken = default)
        {
            for (int attempt = 0; ; attempt++)
            {
                try
                {
                    return await operation();
                }
                catch (Exception ex) when (IsDeadlock(ex) && attempt < maxRetries)
                {
                    int backoffMs = baseDelayMs * (1 << attempt);
                    int jitterMs = Random.Shared.Next(10, 75);
                    await Task.Delay(backoffMs + jitterMs, cancellationToken);
                }
            }
        }

        public static async Task ExecuteWithRetryAsync(
            Func<Task> operation,
            int maxRetries = 3,
            int baseDelayMs = 100,
            CancellationToken cancellationToken = default)
        {
            await ExecuteWithRetryAsync(async () =>
            {
                await operation();
                return true;
            }, maxRetries, baseDelayMs, cancellationToken);
        }

        private static bool IsDeadlock(Exception ex)
        {
            var sqlEx = FindSqlException(ex);
            return sqlEx != null && sqlEx.Number == DeadlockErrorNumber;
        }
    }
}
