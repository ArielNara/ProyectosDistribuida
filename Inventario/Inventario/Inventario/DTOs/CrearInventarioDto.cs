
namespace Inventario.Api.DTOs
{
    public class CrearInventarioDto
    {
        public int IdLibro { get; set; }
        public int Stock { get; set; }
        public int StockMinimo { get; set; }
        public string Ubicacion { get; set; } = string.Empty;
    }
}
