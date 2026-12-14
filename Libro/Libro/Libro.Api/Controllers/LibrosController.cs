
using Libro.Api.Data;
using Libro.Api.DTOs;
using Libro.Api.Models;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using System.Text.Json;

namespace Libro.Api.Controllers
{
    [Route("api/[controller]")]
    [ApiController]
    public class LibrosController : ControllerBase
    {
        private readonly LibroDBContext _context;
        private readonly IHttpClientFactory _httpClientFactory;

        public LibrosController(
            LibroDBContext context,
            IHttpClientFactory httpClientFactory)
        {
            _context = context;
            _httpClientFactory = httpClientFactory;
        }

        [HttpGet]
        public async Task<ActionResult<IEnumerable<Libros>>> GetLibros()
        {
            var libros = await _context.Libros
                .AsNoTracking()
                .ToListAsync();

            return Ok(libros);
        }

        [HttpGet("{id}")]
        public async Task<ActionResult<Libros>> GetLibro(int id)
        {
            var libro = await _context.Libros
                .AsNoTracking()
                .FirstOrDefaultAsync(l => l.IdLibro == id);

            if (libro == null)
                return NotFound();

            return Ok(libro);
        }

        [HttpGet("{id:int}/con-inventario")]
        public async Task<IActionResult> GetLibroConInventario(int id)
        {
            var libro = await _context.Libros
                .AsNoTracking()
                .FirstOrDefaultAsync(l => l.IdLibro == id);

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
                    $"api/inventario/por-libro/{id}");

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

                var json = await respuesta.Content.ReadAsStringAsync();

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
        public async Task<ActionResult<Libros>> PostLibro(Libros libro)
        {
            _context.Libros.Add(libro);
            await _context.SaveChangesAsync();

            return CreatedAtAction(
                "GetLibro",
                new { id = libro.IdLibro },
                libro);
        }

        [HttpPut("{id}")]
        public async Task<IActionResult> ActualizarLibro(int id, Libros libro)
        {
            if (id != libro.IdLibro)
                return BadRequest();

            _context.Entry(libro).State = EntityState.Modified;
            await _context.SaveChangesAsync();

            return NoContent();
        }

        [HttpDelete("{id}")]
        public async Task<IActionResult> EliminarLibro(int id)
        {
            var libro = await _context.Libros.FindAsync(id);

            if (libro == null)
                return NotFound();

            _context.Libros.Remove(libro);
            await _context.SaveChangesAsync();

            return NoContent();
        }



        [HttpPost("{id:int}/crear-inventario")]
        public async Task<IActionResult> CrearInventario(
            int id,
            CrearInventarioDto dto)
        {
            var libro = await _context.Libros
                .AsNoTracking()
                .FirstOrDefaultAsync(l => l.IdLibro == id);

            if (libro == null)
            {
                return NotFound(new
                {
                    mensaje = "El libro no existe."
                });
            }
            dto.IdLibro = id;
            var cliente = _httpClientFactory.CreateClient("Inventario.Api");
            try
            {
                using var respuesta = await cliente.PostAsJsonAsync(
                    "api/Inventario/desde-libro",
                    dto);

                var json = await respuesta.Content.ReadAsStringAsync();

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
