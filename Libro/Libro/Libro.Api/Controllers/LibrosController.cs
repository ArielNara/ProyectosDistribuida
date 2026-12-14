using Libro.Api.Data;
using Libro.Api.DTOs;
using Libro.Api.Models;
using Libro.Api.Services;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using System.Net.Http.Json;
using System.Text.Json;

namespace Libro.Api.Controllers
{
    [Route("api/[controller]")]
    [ApiController]
    public class LibrosController : ControllerBase
    {
        private readonly LibroDBContext _context;
        private readonly IHttpClientFactory _httpClientFactory;
        private readonly BulkInsertService _bulkInsertService;
        private readonly IdempotencyService _idempotencyService;

        public LibrosController(
            LibroDBContext context,
            IHttpClientFactory httpClientFactory,
            BulkInsertService bulkInsertService,
            IdempotencyService idempotencyService)
        {
            _context = context;
            _httpClientFactory = httpClientFactory;
            _bulkInsertService = bulkInsertService;
            _idempotencyService = idempotencyService;
        }

        [HttpGet]
        public async Task<IActionResult> GetLibros(
            [FromQuery] int page = 1,
            [FromQuery] int pageSize = 50,
            CancellationToken cancellationToken = default)
        {
            page = Math.Max(1, page);
            pageSize = Math.Clamp(pageSize, 1, 500);

            var total = await _context.Libros.AsNoTracking().CountAsync(cancellationToken);
            var items = await _context.Libros
                .AsNoTracking()
                .OrderBy(l => l.IdLibro)
                .Skip((page - 1) * pageSize)
                .Take(pageSize)
                .ToListAsync(cancellationToken);

            return Ok(new
            {
                page,
                pageSize,
                total,
                totalPages = (int)Math.Ceiling(total / (double)pageSize),
                items
            });
        }

        [HttpGet("{id:int}")]
        public async Task<ActionResult<Libros>> GetLibro(int id, CancellationToken cancellationToken = default)
        {
            var libro = await _context.Libros
                .AsNoTracking()
                .FirstOrDefaultAsync(l => l.IdLibro == id, cancellationToken);

            if (libro == null)
                return NotFound();

            return Ok(libro);
        }

        [HttpGet("{id:int}/con-inventario")]
        public async Task<IActionResult> GetLibroConInventario(int id, CancellationToken cancellationToken = default)
        {
            var libro = await _context.Libros
                .AsNoTracking()
                .FirstOrDefaultAsync(l => l.IdLibro == id, cancellationToken);

            if (libro == null)
            {
                return NotFound(new
                {
                    mensaje = "El libro no existe."
                });
            }

            var cliente = _httpClientFactory.CreateClient("Inventario.Api");

            try
            {
                using var respuesta = await cliente.GetAsync(
                    $"api/inventario/por-libro/{id}",
                    cancellationToken);

                if (respuesta.StatusCode == System.Net.HttpStatusCode.NotFound)
                {
                    return Ok(new
                    {
                        libro,
                        inventario = (InventarioDtos?)null,
                        mensaje = "El libro existe, pero no tiene inventario registrado."
                    });
                }

                respuesta.EnsureSuccessStatusCode();

                var json = await respuesta.Content.ReadAsStringAsync(cancellationToken);

                var inventario = JsonSerializer.Deserialize<InventarioDtos>(
                    json,
                    new JsonSerializerOptions
                    {
                        PropertyNameCaseInsensitive = true
                    });

                return Ok(new
                {
                    libro,
                    inventario,
                    mensaje = "Información del libro e inventario obtenida correctamente."
                });
            }
            catch (TaskCanceledException)
            {
                return StatusCode(
                    StatusCodes.Status504GatewayTimeout,
                    new
                    {
                        mensaje = "Se agotó el tiempo de espera de Inventario.Api."
                    });
            }
            catch (HttpRequestException)
            {
                return StatusCode(
                    StatusCodes.Status503ServiceUnavailable,
                    new
                    {
                        mensaje = "Servicio no disponible de Inventario.Api."
                    });
            }
            catch (JsonException)
            {
                return StatusCode(
                    StatusCodes.Status502BadGateway,
                    new
                    {
                        mensaje = "Inventario.Api devolvió un JSON inválido."
                    });
            }
        }

        [HttpPost]
        public async Task<IActionResult> PostLibro(
            [FromBody] Libros libro,
            CancellationToken cancellationToken = default)
        {
            var idempotencyKey = Request.Headers["Idempotency-Key"].FirstOrDefault();

            var result = await _idempotencyService.ExecuteAsync(
                idempotencyKey,
                "POST /api/libros",
                new { libro.Titulo, libro.Autor, libro.Isbn, libro.Precio, libro.Estado },
                async () =>
                {
                    await SqlRetryHelper.ExecuteWithRetryAsync(async () =>
                    {
                        if (libro.FechaCreacion == default)
                        {
                            libro.FechaCreacion = DateTime.UtcNow;
                        }

                        _context.Libros.Add(libro);
                        await _context.SaveChangesAsync(cancellationToken);
                    }, cancellationToken: cancellationToken);

                    return (StatusCodes.Status201Created, (object)libro);
                },
                cancellationToken);

            if (result.IsReplay)
            {
                Response.Headers["X-Idempotency-Replay"] = "true";
            }

            return new ContentResult
            {
                StatusCode = result.StatusCode,
                Content = result.ResponseJson,
                ContentType = "application/json; charset=utf-8"
            };
        }

        [HttpPost("lote")]
        [RequestSizeLimit(104_857_600)]
        public async Task<IActionResult> PostLibrosLote(
            [FromBody] List<Libros> libros,
            [FromQuery] int batchSize = 5000,
            CancellationToken cancellationToken = default)
        {
            if (libros == null || libros.Count == 0)
            {
                return BadRequest(new { mensaje = "Debe enviar al menos un libro en el lote." });
            }

            var idempotencyKey = Request.Headers["Idempotency-Key"].FirstOrDefault();

            var hashPayload = new
            {
                count = libros.Count,
                batchSize,
                firstIsbn = libros[0].Isbn,
                lastIsbn = libros[^1].Isbn
            };

            var result = await _idempotencyService.ExecuteAsync(
                idempotencyKey,
                "POST /api/libros/lote",
                hashPayload,
                async () =>
                {
                    var bulkResult = await _bulkInsertService.InsertarLibrosLoteAsync(
                        libros,
                        batchSize,
                        cancellationToken);

                    return (StatusCodes.Status201Created, (object)bulkResult);
                },
                cancellationToken);

            if (result.IsReplay)
            {
                Response.Headers["X-Idempotency-Replay"] = "true";
            }

            return new ContentResult
            {
                StatusCode = result.StatusCode,
                Content = result.ResponseJson,
                ContentType = "application/json; charset=utf-8"
            };
        }

        [HttpPut("{id:int}")]
        public async Task<IActionResult> ActualizarLibro(
            int id,
            [FromBody] Libros libro,
            CancellationToken cancellationToken = default)
        {
            if (id != libro.IdLibro)
                return BadRequest();

            await SqlRetryHelper.ExecuteWithRetryAsync(async () =>
            {
                _context.Entry(libro).State = EntityState.Modified;
                await _context.SaveChangesAsync(cancellationToken);
            }, cancellationToken: cancellationToken);

            return NoContent();
        }

        [HttpDelete("{id:int}")]
        public async Task<IActionResult> EliminarLibro(int id, CancellationToken cancellationToken = default)
        {
            var libro = await _context.Libros.FindAsync(new object[] { id }, cancellationToken);

            if (libro == null)
                return NotFound();

            await SqlRetryHelper.ExecuteWithRetryAsync(async () =>
            {
                _context.Libros.Remove(libro);
                await _context.SaveChangesAsync(cancellationToken);
            }, cancellationToken: cancellationToken);

            return NoContent();
        }

        [HttpPost("{id:int}/crear-inventario")]
        public async Task<IActionResult> CrearInventario(
            int id,
            [FromBody] CrearInventarioDto dto,
            CancellationToken cancellationToken = default)
        {
            var libro = await _context.Libros
                .AsNoTracking()
                .FirstOrDefaultAsync(l => l.IdLibro == id, cancellationToken);

            if (libro == null)
            {
                return NotFound(new
                {
                    mensaje = "El libro no existe."
                });
            }

            dto.IdLibro = id;
            var cliente = _httpClientFactory.CreateClient("Inventario.Api");
            var idempotencyKey = Request.Headers["Idempotency-Key"].FirstOrDefault();

            try
            {
                using var request = new HttpRequestMessage(HttpMethod.Post, "api/Inventario/desde-libro")
                {
                    Content = JsonContent.Create(dto)
                };

                if (!string.IsNullOrWhiteSpace(idempotencyKey))
                {
                    request.Headers.TryAddWithoutValidation("Idempotency-Key", idempotencyKey);
                }

                using var respuesta = await cliente.SendAsync(request, cancellationToken);

                var json = await respuesta.Content.ReadAsStringAsync(cancellationToken);

                if (respuesta.Headers.TryGetValues("X-Idempotency-Replay", out var replayValues))
                {
                    Response.Headers["X-Idempotency-Replay"] = string.Join(",", replayValues);
                }

                if (!respuesta.IsSuccessStatusCode)
                {
                    return StatusCode(
                        (int)respuesta.StatusCode,
                        new
                        {
                            mensaje = "No se pudo registrar el inventario.",
                            detalle = json
                        });
                }

                return Ok(new
                {
                    mensaje = "Inventario registrado correctamente desde Libro.Api.",
                    libro,
                    inventario = JsonSerializer.Deserialize<object>(json)
                });
            }
            catch (TaskCanceledException)
            {
                return StatusCode(504, new
                {
                    mensaje = "Se agotó el tiempo de espera de Inventario.Api."
                });
            }
            catch (HttpRequestException)
            {
                return StatusCode(503, new
                {
                    mensaje = "Servicio no disponible de Inventario.Api."
                });
            }
        }
    }
}

