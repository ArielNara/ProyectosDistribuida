using Inventario.Api.Data;
using Inventario.Api.Middleware;
using Inventario.Api.Services;
using Microsoft.EntityFrameworkCore;

var builder = WebApplication.CreateBuilder(args);

// Permitir payloads grandes para inserciones masivas (/api/inventario/lote)
builder.WebHost.ConfigureKestrel(options =>
{
    options.Limits.MaxRequestBodySize = 100 * 1024 * 1024; // 100 MB
});

builder.Services.AddControllers();

builder.Services.AddDbContext<InventarioDBContext>(options =>
    options.UseSqlServer(
        builder.Configuration.GetConnectionString("InventarioConnection")
    ));

// Servicios de inserción masiva e idempotencia
builder.Services.AddSingleton<BulkInsertService>();
builder.Services.AddSingleton<IdempotencyService>();

builder.Services.AddEndpointsApiExplorer();
builder.Services.AddSwaggerGen();

var libroBaseUrl = builder.Configuration["Servicios:LibroApi"];
if (string.IsNullOrWhiteSpace(libroBaseUrl))
{
    libroBaseUrl = "http://localhost:5000/";
}
if (!libroBaseUrl.EndsWith('/'))
{
    libroBaseUrl += "/";
}

builder.Services.AddHttpClient("Libro.Api", client =>
{
    client.BaseAddress = new Uri(libroBaseUrl);
    client.Timeout = TimeSpan.FromSeconds(120);
});

var app = builder.Build();

// Middleware global de resiliencia SQL (409, 503, 504)
app.UseMiddleware<SqlExceptionMiddleware>();

// Swagger habilitado en todos los entornos
app.UseSwagger();
app.UseSwaggerUI();

// Sin UseHttpsRedirection() en LAN HTTP

app.UseAuthorization();

// Healthcheck para verificación desde L1..L6
app.MapGet("/health", async (InventarioDBContext db, CancellationToken ct) =>
{
    try
    {
        var canConnect = await db.Database.CanConnectAsync(ct);
        if (!canConnect)
        {
            return Results.Json(
                new { status = "Unhealthy", service = "Inventario.Api", database = "Disconnected", timestamp = DateTime.UtcNow },
                statusCode: StatusCodes.Status503ServiceUnavailable);
        }

        return Results.Ok(new
        {
            status = "Healthy",
            service = "Inventario.Api",
            database = "Connected",
            libroApi = libroBaseUrl,
            timestamp = DateTime.UtcNow
        });
    }
    catch (Exception ex)
    {
        return Results.Json(
            new { status = "Unhealthy", service = "Inventario.Api", error = ex.Message, timestamp = DateTime.UtcNow },
            statusCode: StatusCodes.Status503ServiceUnavailable);
    }
});

app.MapControllers();

app.Run();