using Libro.Api.Data;
using Libro.Api.Middleware;
using Libro.Api.Services;
using Microsoft.EntityFrameworkCore;

var builder = WebApplication.CreateBuilder(args);

// Permitir payloads grandes para inserciones masivas (/api/libros/lote)
builder.WebHost.ConfigureKestrel(options =>
{
    options.Limits.MaxRequestBodySize = 100 * 1024 * 1024; // 100 MB
});

// Registrar controladores
builder.Services.AddControllers();

// Conexión a SQL Server
builder.Services.AddDbContext<LibroDBContext>(options =>
    options.UseSqlServer(
        builder.Configuration.GetConnectionString("LibrosConnection")
    ));

// Servicios de inserción masiva e idempotencia
builder.Services.AddSingleton<BulkInsertService>();
builder.Services.AddSingleton<IdempotencyService>();

// Registrar HttpClient para Inventario.Api leyendo Servicios:InventarioApi
var inventarioBaseUrl = builder.Configuration["Servicios:InventarioApi"];
if (string.IsNullOrWhiteSpace(inventarioBaseUrl))
{
    inventarioBaseUrl = "http://localhost:5001/";
}
if (!inventarioBaseUrl.EndsWith('/'))
{
    inventarioBaseUrl += "/";
}

builder.Services.AddHttpClient("Inventario.Api", client =>
{
    client.BaseAddress = new Uri(inventarioBaseUrl);
    client.Timeout = TimeSpan.FromSeconds(120);
});

// Swagger
builder.Services.AddEndpointsApiExplorer();
builder.Services.AddSwaggerGen();

var app = builder.Build();

// Middleware global de resiliencia SQL (409, 503, 504)
app.UseMiddleware<SqlExceptionMiddleware>();

// Swagger habilitado en todos los entornos
app.UseSwagger();
app.UseSwaggerUI();

// Sin UseHttpsRedirection() en LAN HTTP

app.UseAuthorization();

// Healthcheck para verificación desde L1..L6
app.MapGet("/health", async (LibroDBContext db, CancellationToken ct) =>
{
    try
    {
        var canConnect = await db.Database.CanConnectAsync(ct);
        if (!canConnect)
        {
            return Results.Json(
                new { status = "Unhealthy", service = "Libro.Api", database = "Disconnected", timestamp = DateTime.UtcNow },
                statusCode: StatusCodes.Status503ServiceUnavailable);
        }

        return Results.Ok(new
        {
            status = "Healthy",
            service = "Libro.Api",
            database = "Connected",
            inventarioApi = inventarioBaseUrl,
            timestamp = DateTime.UtcNow
        });
    }
    catch (Exception ex)
    {
        return Results.Json(
            new { status = "Unhealthy", service = "Libro.Api", error = ex.Message, timestamp = DateTime.UtcNow },
            statusCode: StatusCodes.Status503ServiceUnavailable);
    }
});

app.MapControllers();

app.Run();

