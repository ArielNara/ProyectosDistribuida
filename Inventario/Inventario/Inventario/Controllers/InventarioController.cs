
using Inventario.Api.Data;
using Inventario.Api.DTOs;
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

        public InventarioController(
            InventarioDBContext context,
            IHttpClientFactory httpClientFactory)
        {
            _context = context;
            _httpClientFactory = httpClientFactory;
        }

        [HttpGet]
        public async Task<ActionResult<IEnumerable<InventarioModel>>> GetInventario()
        {
            var inventario = await _context.Inventarios
                .AsNoTracking()
                .ToListAsync();
            return Ok(inventario);
        }

        [HttpGet("{id}")]
        public async Task<ActionResult<InventarioModel>> GetInventario(int id)
        {
            var inventario = await _context.Inventarios
                .AsNoTracking()
                .FirstOrDefaultAsync(i => i.IdInventario == id);

            if (inventario == null)
            {
                return NotFound();
            }

            return Ok(inventario);
        }

        [HttpGet("por-Libro/{IdLibro:int}")]
        public async Task<ActionResult<InventarioModel>> GetInventarioPorLibro(int IdLibro)
        {
            var inventario = await _context.Inventarios
                .AsNoTracking()
                .FirstOrDefaultAsync(i => i.IdLibro == IdLibro);

            if (inventario == null)
                return NotFound();

            return Ok(inventario);
        }

        // NUEVO GET: Inventario con información del libro
        [HttpGet("{id:int}/con-libro")]
        public async Task<IActionResult> GetInventarioConLibro(int id)
        {
            var inventario = await _context.Inventarios
                .AsNoTracking()
                .FirstOrDefaultAsync(i => i.IdInventario == id);

            if (inventario == null)
                return NotFound(new { mensaje = "El inventario no existe." });

            var cliente = _httpClientFactory.CreateClient("Libro.Api");

            try
            {
                using var respuesta = await cliente.GetAsync(
                    $"api/Libros/{inventario.IdLibro}");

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

                var json = await respuesta.Content.ReadAsStringAsync();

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
        public async Task<ActionResult<InventarioModel>> PostInventario(InventarioModel inventario)
        {
            _context.Inventarios.Add(inventario);
            await _context.SaveChangesAsync();

            return CreatedAtAction(
                "GetInventario",
                new { id = inventario.IdInventario },
                inventario
            );
        }

        [HttpPut("{id}")]
        public async Task<IActionResult> ActualizarInventario(int id, InventarioModel inventario)
        {
            if (id != inventario.IdInventario)
            {
                return BadRequest();
            }

            var existe = await _context.Inventarios
                .AnyAsync(i => i.IdInventario == id);

            if (!existe)
            {
                return NotFound();
            }

            _context.Entry(inventario).State = EntityState.Modified;

            await _context.SaveChangesAsync();

            return NoContent();
        }

        [HttpDelete("{id}")]
        public async Task<IActionResult> EliminarInventario(int id)
        {
            var inventario = await _context.Inventarios.FindAsync(id);

            if (inventario == null)
            {
                return NotFound();
            }

            _context.Inventarios.Remove(inventario);
            await _context.SaveChangesAsync();

            return NoContent();
        }


        [HttpPost("desde-libro")]
        public async Task<ActionResult<InventarioModel>> PostInventarioDesdeLibro(
    CrearInventarioDto dto)
        {
            var existe = await _context.Inventarios
                .AnyAsync(i => i.IdLibro == dto.IdLibro);

            if (existe)
            {
                return Conflict(new
                {
                    mensaje = "Este libro ya tiene un inventario registrado."
                });
            }
            var inventario = new InventarioModel
            {
                IdLibro = dto.IdLibro,
                Stock = dto.Stock,
                StockMinimo = dto.StockMinimo,
                Ubicacion = dto.Ubicacion
            };
            _context.Inventarios.Add(inventario);
            await _context.SaveChangesAsync();

            return CreatedAtAction(
                nameof(GetInventario),
                new { id = inventario.IdInventario },
                inventario
            );
        }
    }
}
