namespace Inventario.DTOs
{
    public class InventarioDto
    {




        public int IdInventario { get; set;  }
        public int IdLibro {  get; set; }
        public int Stock {  get; set; }
        public int StockMinimo {  get; set; }
        public string? Ubicacion {  get; set; }

    }
}
