using Microsoft.EntityFrameworkCore;

namespace Inventario.Api.Data
{
    public class InventarioDBContext : DbContext
    {
        public InventarioDBContext(DbContextOptions<InventarioDBContext> options)
            : base(options)
        {

        }

        public DbSet<Models.Inventario> Inventarios { get; set; }
    }
}