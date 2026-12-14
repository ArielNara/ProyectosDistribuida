using Inventario.Api.Data;
using Inventario.Api.DTOs;
using Inventario.Api.Services;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using System.Text.Json;
using InventarioModel = Inventario.Api.Models.Inventario;

namespace Inventario.Api.Controllers
{
    [Route("api/[controller]")]
    [ApiController]
    public class InventarioController : ControllerBase
    {
        private readonly InventarioDBContext _context;
        private readonly IHttpClientFactory _httpClientFactory;
        private readonly BulkInsertService _bulkInsertService;
        private readonly IdempotencyService _idempotencyService;

        public InventarioController(
            InventarioDBContext context,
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
        public async Task<IActionResult> GetInventario(
            [FromQuery] int page = 1,
            [FromQuery] int pageSize = 50,
            CancellationToken cancellationToken = default)
        {
            page = Math.Max(1, page);
            pageSize = Math.Clamp(pageSize, 1, 500);

            var total = await _context.Inventarios.AsNoTracking().CountAsync(cancellationToken);
            var items = await _context.Inventarios
                .AsNoTracking()
                .OrderBy(i => i.IdInventario)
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
        public async Task<ActionResult<InventarioModel>> GetInventario(int id, CancellationToken cancellationToken = default)
        {
            var inventario = await _context.Inventarios
                .AsNoTracking()
                .FirstOrDefaultAsync(i => i.IdInventario == id, cancellationToken);

            if (inventario == null)
            {
                return NotFound();
            }

            return Ok(inventario);
        }

        [HttpGet("por-Libro/{IdLibro:int}")]
        public async Task<ActionResult<InventarioModel>> GetInventarioPorLibro(int IdLibro, CancellationToken cancellationToken = default)
        {
            var inventario = await _context.Inventarios
                .AsNoTracking()
                .FirstOrDefaultAsync(i => i.IdLibro == IdLibro, cancellationToken);

            if (inventario == null)
                return NotFound();

            return Ok(inventario);
        }

        // NUEVO GET: Inventario con información del libro
        [HttpGet("{id:int}/con-libro")]
        public async Task<IActionResult> GetInventarioConLibro(int id, CancellationToken cancellationToken = default)
        {
            var inventario = await _context.Inventarios
                .AsNoTracking()
                .FirstOrDefaultAsync(i => i.IdInventario == id, cancellationToken);

            if (inventario == null)
                return NotFound(new { mensaje = "El inventario no existe." });

            var cliente = _httpClientFactory.CreateClient("Libro.Api");

            try
            {
                using var respuesta = await cliente.GetAsync(
                    $"api/Libros/{inventario.IdLibro}",
                    cancellationToken);

                if (respuesta.StatusCode == System.Net.HttpStatusCode.NotFound)
                {
                    return Ok(new
                    {
                        inventario,
                        libro = (object?)null,
                        mensaje = "El inventario existe, pero el libro no existe."
                    });
                }

                respuesta.EnsureSuccessStatusCode();

                var json = await respuesta.Content.ReadAsStringAsync(cancellationToken);

                var libro = JsonSerializer.Deserialize<object>(
                    json,
                    new JsonSerializerOptions
                    {
                        PropertyNameCaseInsensitive = true
                    });

                return Ok(new
                {
                    inventario,
                    libro,
                    mensaje = "Información del inventario y libro obtenida correctamente."
                });
            }
            catch (TaskCanceledException)
            {
                return StatusCode(504, new
                {
                    mensaje = "Se agotó el tiempo de espera de Libro.Api."
                });
            }
            catch (HttpRequestException)
            {
                return StatusCode(503, new
                {
                    mensaje = "Servicio no disponible de Libro.Api."
                });
            }
            catch (JsonException)
            {
                return StatusCode(502, new
                {
                    mensaje = "Libro.Api devolvió un JSON inválido."
                });
            }
        }

        [HttpPost]
        public async Task<IActionResult> PostInventario(
            [FromBody] InventarioModel inventario,
            CancellationToken cancellationToken = default)
        {
            var idempotencyKey = Request.Headers["Idempotency-Key"].FirstOrDefault();

            var result = await _idempotencyService.ExecuteAsync(
                idempotencyKey,
                "POST /api/inventario",
                new { inventario.IdLibro, inventario.Stock, inventario.StockMinimo, inventario.Ubicacion },
                async () =>
                {
                    await SqlRetryHelper.ExecuteWithRetryAsync(async () =>
                    {
                        if (inventario.FechaActualizacion == default)
                        {
                            inventario.FechaActualizacion = DateTime.UtcNow;
                        }

                        _context.Inventarios.Add(inventario);
                        await _context.SaveChangesAsync(cancellationToken);
                    }, cancellationToken: cancellationToken);

                    return (StatusCodes.Status201Created, (object)inventario);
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
        public async Task<IActionResult> PostInventarioLote(
            [FromBody] List<CrearInventarioDto> inventarios,
            [FromQuery] int batchSize = 5000,
            CancellationToken cancellationToken = default)
        {
            if (inventarios == null || inventarios.Count == 0)
            {
                return BadRequest(new { mensaje = "Debe enviar al menos un registro de inventario en el lote." });
            }

            var idempotencyKey = Request.Headers["Idempotency-Key"].FirstOrDefault();

            var hashPayload = new
            {
                count = inventarios.Count,
                batchSize,
                firstIdLibro = inventarios[0].IdLibro,
                lastIdLibro = inventarios[^1].IdLibro
            };

            var result = await _idempotencyService.ExecuteAsync(
                idempotencyKey,
                "POST /api/inventario/lote",
                hashPayload,
                async () =>
                {
                    var bulkResult = await _bulkInsertService.InsertarInventariosLoteAsync(
                        inventarios,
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
        public async Task<IActionResult> ActualizarInventario(
            int id,
            [FromBody] InventarioModel inventario,
            CancellationToken cancellationToken = default)
        {
            if (id != inventario.IdInventario)
            {
                return BadRequest();
            }

            var existe = await _context.Inventarios
                .AnyAsync(i => i.IdInventario == id, cancellationToken);

            if (!existe)
            {
                return NotFound();
            }

            inventario.FechaActualizacion = DateTime.UtcNow;

            await SqlRetryHelper.ExecuteWithRetryAsync(async () =>
            {
                _context.Entry(inventario).State = EntityState.Modified;
                await _context.SaveChangesAsync(cancellationToken);
            }, cancellationToken: cancellationToken);

            return NoContent();
        }

        [HttpDelete("{id:int}")]
        public async Task<IActionResult> EliminarInventario(int id, CancellationToken cancellationToken = default)
        {
            var inventario = await _context.Inventarios.FindAsync(new object[] { id }, cancellationToken);

            if (inventario == null)
            {
                return NotFound();
            }

            await SqlRetryHelper.ExecuteWithRetryAsync(async () =>
            {
                _context.Inventarios.Remove(inventario);
                await _context.SaveChangesAsync(cancellationToken);
            }, cancellationToken: cancellationToken);

            return NoContent();
        }

        [HttpPost("desde-libro")]
        public async Task<IActionResult> PostInventarioDesdeLibro(
            [FromBody] CrearInventarioDto dto,
            CancellationToken cancellationToken = default)
        {
            var idempotencyKey = Request.Headers["Idempotency-Key"].FirstOrDefault();

            var result = await _idempotencyService.ExecuteAsync(
                idempotencyKey,
                "POST /api/inventario/desde-libro",
                new { dto.IdLibro, dto.Stock, dto.StockMinimo, dto.Ubicacion },
                async () =>
                {
                    var existe = await _context.Inventarios
                        .AnyAsync(i => i.IdLibro == dto.IdLibro, cancellationToken);

                    if (existe)
                    {
                        return (StatusCodes.Status409Conflict, (object)new
                        {
                            mensaje = "Este libro ya tiene un inventario registrado."
                        });
                    }

                    var inventario = new InventarioModel
                    {
                        IdLibro = dto.IdLibro,
                        Stock = dto.Stock,
                        StockMinimo = dto.StockMinimo,
                        Ubicacion = dto.Ubicacion,
                        FechaActualizacion = DateTime.UtcNow
                    };

                    await SqlRetryHelper.ExecuteWithRetryAsync(async () =>
                    {
                        _context.Inventarios.Add(inventario);
                        await _context.SaveChangesAsync(cancellationToken);
                    }, cancellationToken: cancellationToken);

                    return (StatusCodes.Status201Created, (object)inventario);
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
    }
}

