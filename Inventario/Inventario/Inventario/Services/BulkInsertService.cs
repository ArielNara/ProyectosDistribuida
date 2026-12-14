using Inventario.Api.DTOs;
using Microsoft.Data.SqlClient;
using System.Data;
using System.Diagnostics;

namespace Inventario.Api.Services
{
    public record BulkInsertResult(
        int Insertados,
        int BatchSize,
        long DuracionMs,
        double FilasPorSegundo);

    /// <summary>
    /// Servicio de inserción masiva con SqlBulkCopy para dbo.Inventarios.
    /// </summary>
    public class BulkInsertService
    {
        private readonly string _connectionString;

        public BulkInsertService(IConfiguration configuration)
        {
            _connectionString = configuration.GetConnectionString("InventarioConnection")
                ?? throw new InvalidOperationException("No se encontró ConnectionStrings:InventarioConnection.");
        }

        public async Task<BulkInsertResult> InsertarInventariosLoteAsync(
            IReadOnlyList<CrearInventarioDto> inventarios,
            int batchSize = 5000,
            CancellationToken cancellationToken = default)
        {
            if (inventarios == null || inventarios.Count == 0)
            {
                return new BulkInsertResult(0, batchSize, 0, 0);
            }

            int effectiveBatchSize = Math.Clamp(batchSize, 1, 50000);
            var table = ConstruirDataTable(inventarios);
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
                    DestinationTableName = "dbo.Inventarios",
                    BatchSize = effectiveBatchSize,
                    BulkCopyTimeout = 120,
                    EnableStreaming = true
                };

                bulkCopy.ColumnMappings.Add("IdLibro", "IdLibro");
                bulkCopy.ColumnMappings.Add("Stock", "Stock");
                bulkCopy.ColumnMappings.Add("StockMinimo", "StockMinimo");
                bulkCopy.ColumnMappings.Add("Ubicacion", "Ubicacion");
                bulkCopy.ColumnMappings.Add("FechaActualizacion", "FechaActualizacion");

                await bulkCopy.WriteToServerAsync(table, cancellationToken);
            }, cancellationToken: cancellationToken);

            sw.Stop();
            double segundos = Math.Max(sw.Elapsed.TotalSeconds, 0.001);
            double filasPorSegundo = Math.Round(inventarios.Count / segundos, 2);

            return new BulkInsertResult(
                inventarios.Count,
                effectiveBatchSize,
                sw.ElapsedMilliseconds,
                filasPorSegundo);
        }

        private static DataTable ConstruirDataTable(IReadOnlyList<CrearInventarioDto> inventarios)
        {
            var table = new DataTable();
            table.Columns.Add("IdLibro", typeof(int));
            table.Columns.Add("Stock", typeof(int));
            table.Columns.Add("StockMinimo", typeof(int));
            table.Columns.Add("Ubicacion", typeof(string));
            table.Columns.Add("FechaActualizacion", typeof(DateTime));

            var nowUtc = DateTime.UtcNow;

            foreach (var inv in inventarios)
            {
                table.Rows.Add(
                    inv.IdLibro,
                    inv.Stock,
                    inv.StockMinimo,
                    string.IsNullOrWhiteSpace(inv.Ubicacion) ? (object)DBNull.Value : inv.Ubicacion,
                    nowUtc);
            }

            return table;
        }
    }
}
