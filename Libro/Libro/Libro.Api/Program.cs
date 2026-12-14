using Libro.Api.Data;
using Microsoft.EntityFrameworkCore;

var builder = WebApplication.CreateBuilder(args);

// Registrar controladores
builder.Services.AddControllers();

// Conexión a SQL Server
builder.Services.AddDbContext<LibroDBContext>(options =>
    options.UseSqlServer(
        builder.Configuration.GetConnectionString("LibrosConnection")
    ));

// Registrar HttpClient para Inventario.Api
builder.Services.AddHttpClient("Inventario.Api", client =>
{
    client.BaseAddress = new Uri("https://localhost:7275/");
    client.Timeout = TimeSpan.FromSeconds(10);
});

// Swagger
builder.Services.AddEndpointsApiExplorer();
builder.Services.AddSwaggerGen();

var app = builder.Build();

// Configuración del pipeline
// Swagger habilitado en todos los entornos
app.UseSwagger();
app.UseSwaggerUI();

// Solo redirigir a HTTPS si hay certificado configurado
// app.UseHttpsRedirection();

app.UseAuthorization();

app.MapControllers();

app.Run();
