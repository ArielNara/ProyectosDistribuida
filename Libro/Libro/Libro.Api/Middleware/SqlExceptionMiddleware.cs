using Libro.Api.Services;
using System.Text.Json;

namespace Libro.Api.Middleware
{
    /// <summary>
    /// Middleware global que traduce errores transitorios y de integridad de SQL Server
    /// a códigos HTTP semánticos (409, 503, 504, 400).
    /// </summary>
    public class SqlExceptionMiddleware
    {
        private readonly RequestDelegate _next;
        private readonly ILogger<SqlExceptionMiddleware> _logger;

        public SqlExceptionMiddleware(RequestDelegate next, ILogger<SqlExceptionMiddleware> logger)
        {
            _next = next;
            _logger = logger;
        }

        public async Task InvokeAsync(HttpContext context)
        {
            try
            {
                await _next(context);
            }
            catch (Exception ex)
            {
                var sqlEx = SqlRetryHelper.FindSqlException(ex);
                if (sqlEx == null)
                {
                    throw;
                }

                var (statusCode, error, mensaje) = sqlEx.Number switch
                {
                    2627 or 2601 => (
                        StatusCodes.Status409Conflict,
                        "Conflict",
                        "Registro duplicado: ya existe un libro con el mismo ISBN o clave única."
                    ),
                    1205 => (
                        StatusCodes.Status503ServiceUnavailable,
                        "Deadlock",
                        "Conflicto de concurrencia (deadlock 1205) en SQL Server tras reintentos. Intente nuevamente."
                    ),
                    -2 => (
                        StatusCodes.Status504GatewayTimeout,
                        "SqlTimeout",
                        "Se agotó el tiempo de espera ejecutando la operación en SQL Server."
                    ),
                    547 => (
                        StatusCodes.Status400BadRequest,
                        "ForeignKeyViolation",
                        "Violación de integridad referencial o restricción CHECK en SQL Server."
                    ),
                    _ => (
                        StatusCodes.Status500InternalServerError,
                        "SqlError",
                        "Error interno en SQL Server al procesar la solicitud."
                    )
                };

                _logger.LogWarning(
                    "SQL Error {SqlErrorNumber} en {Method} {Path} -> HTTP {StatusCode}: {Message}",
                    sqlEx.Number,
                    context.Request.Method,
                    context.Request.Path,
                    statusCode,
                    sqlEx.Message);

                if (context.Response.HasStarted)
                {
                    throw;
                }

                context.Response.Clear();
                context.Response.StatusCode = statusCode;
                context.Response.ContentType = "application/json; charset=utf-8";

                var payload = JsonSerializer.Serialize(new
                {
                    error,
                    sqlErrorNumber = sqlEx.Number,
                    mensaje,
                    traceId = context.TraceIdentifier
                });

                await context.Response.WriteAsync(payload);
            }
        }
    }
}
