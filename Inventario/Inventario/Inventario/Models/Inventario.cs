using System.ComponentModel.DataAnnotations;
using System.ComponentModel.DataAnnotations.Schema;

namespace Inventario.Api.Models
{
    [Table("Inventarios")]
    public class Inventario
    {
        [Key]
        [Column("IdInventario")]
        public int IdInventario { get; set; }
        
        [Required]
        [Column("IdLibro")]
        public int IdLibro { get; set; }

        [Column("Stock")]
        public int Stock { get; set; }

        [Column("StockMinimo")]
        public int StockMinimo { get; set; }

        [StringLength(100)]
        [Column("Ubicacion")]
        public string? Ubicacion { get; set; }

        [Column("FechaActualizacion")]
        public DateTime FechaActualizacion { get; set; } = DateTime.UtcNow;
    }
}