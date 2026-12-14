-- ============================================================================
-- sql/analisis/04_statistics_time_io.sql
-- Rol: Laptop 2 (Benchmark controlado T-SQL)
-- Propósito: Medir exactamente lecturas lógicas, físicas y tiempos CPU/Elapsed
--            con SET STATISTICS TIME/IO ON comparando:
--              (A) 1.000 INSERT individuales (1 transacción por fila)
--              (B) 1.000 filas en un solo INSERT por lote (set-based)
--            Luego limpia los registros de prueba para no contaminar la BD.
-- ============================================================================

USE [LibroDBAPI];
GO

SET NOCOUNT ON;
GO

PRINT N'=== PRUEBA A: 1.000 INSERT individuales (autocommit por fila) ===';
SET STATISTICS TIME ON;
SET STATISTICS IO ON;

DECLARE @i INT = 1;
DECLARE @inicioA DATETIME2(3) = SYSUTCDATETIME();

WHILE @i <= 1000
BEGIN
    INSERT INTO dbo.Libros (Titulo, Autor, Isbn, Precio, Estado)
    VALUES (
        CONCAT(N'Libro Indiv ', @i),
        N'Autor Benchmark',
        CONCAT('BENCH-IND-', @i),
        29.99,
        1
    );
    SET @i += 1;
END

DECLARE @finA DATETIME2(3) = SYSUTCDATETIME();
SET STATISTICS TIME OFF;
SET STATISTICS IO OFF;

PRINT CONCAT(N'Duración total Prueba A (ms): ', DATEDIFF(MILLISECOND, @inicioA, @finA));
GO

PRINT N'=== PRUEBA B: 1.000 filas en un solo INSERT por lote (set-based) ===';
SET STATISTICS TIME ON;
SET STATISTICS IO ON;

DECLARE @inicioB DATETIME2(3) = SYSUTCDATETIME();

;WITH Nums AS
(
    SELECT TOP (1000) ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) AS n
    FROM sys.all_objects a
    CROSS JOIN sys.all_objects b
)
INSERT INTO dbo.Libros (Titulo, Autor, Isbn, Precio, Estado)
SELECT
    CONCAT(N'Libro Lote ', n),
    N'Autor Benchmark',
    CONCAT('BENCH-LOT-', n),
    29.99,
    1
FROM Nums;

DECLARE @finB DATETIME2(3) = SYSUTCDATETIME();
SET STATISTICS TIME OFF;
SET STATISTICS IO OFF;

PRINT CONCAT(N'Duración total Prueba B (ms): ', DATEDIFF(MILLISECOND, @inicioB, @finB));
GO

-- Limpiar solo los registros de este benchmark controlado
DELETE FROM dbo.Libros WHERE Isbn LIKE 'BENCH-IND-%' OR Isbn LIKE 'BENCH-LOT-%';
PRINT N'Registros temporales de benchmark eliminados.';
GO
