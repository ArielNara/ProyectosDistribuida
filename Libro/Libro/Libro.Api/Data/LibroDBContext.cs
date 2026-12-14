using Microsoft.EntityFrameworkCore;

namespace Libro.Api.Data
{
    public class LibroDBContext : DbContext
    {
        
        public LibroDBContext(DbContextOptions<LibroDBContext> options) : base(options)
        {


        }
        public DbSet<Models.Libros> Libros { get; set; } 
    }
}
