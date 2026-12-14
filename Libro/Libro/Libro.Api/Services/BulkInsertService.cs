using Microsoft.Data.SqlClient;
using System.Data;
using System.Diagnostics;

namespace Libro.Api.Services
{
    public record BulkInsertResult(
        int Insertados,
        int BatchSize,
        long DuracionMs,
        double FilasPorSegundo);

    /// <summary>
    /// Servicio de inserción masiva con SqlBulkCopy para dbo.Libros.
    /// </summary>
    public class BulkInsertService
    {
        private readonly string _connectionString;

        public BulkInsertService(IConfiguration configuration)
        {
            _connectionString = configuration.GetConnectionString("LibrosConnection")
                ?? throw new InvalidOperationException("No se encontró ConnectionStrings:LibrosConnection.");
        }

        public async Task<BulkInsertResult> InsertarLibrosLoteAsync(
            IReadOnlyList<Models.Libros> libros,
            int batchSize = 5000,
            CancellationToken cancellationToken = default)
        {
            if (libros == null || libros.Count == 0)
            {
                return new BulkInsertResult(0, batchSize, 0, 0);
            }

            int effectiveBatchSize = Math.Clamp(batchSize, 1, 50000);
            var table = ConstruirDataTable(libros);
            var sw = Stopwatch.StartNew();

            await SqlRetryHelper.ExecuteWithRetryAsync(async () =>
            {
                await using var connection = new SqlConnection(_connectionString);
                await connection.OpenAsync(cancellationToken);

                using var bulkCopy = new SqlBulkCopy(
                    connection,
                    SqlBulkCopyOptions.CheckConstraints | SqlBulkCopyOptions.FireTriggers,
                    externalTransaction: null)
                {
                    DestinationTableName = "dbo.Libros",
                    BatchSize = effectiveBatchSize,
                    BulkCopyTimeout = 120,
                    EnableStreaming = true
                };

                bulkCopy.ColumnMappings.Add("Titulo", "Titulo");
                bulkCopy.ColumnMappings.Add("Autor", "Autor");
                bulkCopy.ColumnMappings.Add("Isbn", "Isbn");
                bulkCopy.ColumnMappings.Add("Precio", "Precio");
                bulkCopy.ColumnMappings.Add("Estado", "Estado");
                bulkCopy.ColumnMappings.Add("FechaCreacion", "FechaCreacion");

                await bulkCopy.WriteToServerAsync(table, cancellationToken);
            }, cancellationToken: cancellationToken);

            sw.Stop();
            double segundos = Math.Max(sw.Elapsed.TotalSeconds, 0.001);
            double filasPorSegundo = Math.Round(libros.Count / segundos, 2);

            return new BulkInsertResult(
                libros.Count,
                effectiveBatchSize,
                sw.ElapsedMilliseconds,
                filasPorSegundo);
        }

        private static DataTable ConstruirDataTable(IReadOnlyList<Models.Libros> libros)
        {
            var table = new DataTable();
            table.Columns.Add("Titulo", typeof(string));
            table.Columns.Add("Autor", typeof(string));
            table.Columns.Add("Isbn", typeof(string));
            table.Columns.Add("Precio", typeof(decimal));
            table.Columns.Add("Estado", typeof(bool));
            table.Columns.Add("FechaCreacion", typeof(DateTime));

            var nowUtc = DateTime.UtcNow;

            foreach (var libro in libros)
            {
                var fecha = libro.FechaCreacion == default ? nowUtc : libro.FechaCreacion;
                table.Rows.Add(
                    libro.Titulo ?? string.Empty,
                    libro.Autor ?? string.Empty,
                    libro.Isbn ?? string.Empty,
                    libro.Precio,
                    libro.Estado,
                    fecha);
            }

            return table;
        }
    }
}
