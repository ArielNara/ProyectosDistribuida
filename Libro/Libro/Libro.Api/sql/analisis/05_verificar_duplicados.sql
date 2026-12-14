-- ============================================================================
-- sql/analisis/05_verificar_duplicados.sql
-- Rol: Laptop 2 (Auditoría de integridad, duplicados y tamaño de tablas)
-- Propósito: Confirmar 0 duplicados en ISBN / IdempotencyKey tras pruebas de
--            carga y reintentos, y reportar volumen y espacio ocupado en disco.
-- ============================================================================

USE [LibroDBAPI];
GO

SET NOCOUNT ON;
GO

-- 1. Conteos generales
SELECT
    (SELECT COUNT(*) FROM dbo.Libros)                AS TotalLibros,
    (SELECT COUNT(DISTINCT Isbn) FROM dbo.Libros)    AS IsbnUnicos,
    (SELECT COUNT(*) FROM dbo.Inventarios)           AS TotalInventarios,
    (SELECT COUNT(*) FROM dbo.SolicitudesProcesadas) AS TotalSolicitudesIdempotencia;
GO

-- 2. Verificación de duplicados por ISBN (DEBE DEVOLVER 0 FILAS)
SELECT
    Isbn,
    COUNT(*) AS CantidadDuplicados
FROM dbo.Libros
GROUP BY Isbn
HAVING COUNT(*) > 1;
GO

-- 3. Distribución de registros por Laptop cliente (basado en prefijo L2-, L3-, etc.)
SELECT
    CASE
        WHEN CHARINDEX('-', Isbn) > 0 THEN LEFT(Isbn, CHARINDEX('-', Isbn) - 1)
        ELSE 'OTRO'
    END AS ClientePrefijo,
    COUNT(*) AS LibrosInsertados
FROM dbo.Libros
GROUP BY
    CASE
        WHEN CHARINDEX('-', Isbn) > 0 THEN LEFT(Isbn, CHARINDEX('-', Isbn) - 1)
        ELSE 'OTRO'
    END
ORDER BY ClientePrefijo;
GO

-- 4. Verificar inventarios huérfanos (DEBE SER 0 gracias a FK_Inventarios_Libros)
SELECT COUNT(*) AS InventariosHuerfanos
FROM dbo.Inventarios i
LEFT JOIN dbo.Libros l ON i.IdLibro = l.IdLibro
WHERE l.IdLibro IS NULL;
GO

-- 5. Resumen de estados en SolicitudesProcesadas
SELECT
    Endpoint,
    EstadoProcesamiento,
    StatusCode,
    COUNT(*) AS Cantidad
FROM dbo.SolicitudesProcesadas
GROUP BY Endpoint, EstadoProcesamiento, StatusCode
ORDER BY Endpoint, EstadoProcesamiento, StatusCode;
GO

-- 6. Tamaño en MB de tablas e índices en LibroDBAPI
SELECT
    t.name                                                               AS Tabla,
    SUM(CASE WHEN i.index_id IN (0, 1) THEN ps.row_count ELSE 0 END)     AS Filas,
    CAST(SUM(ps.reserved_page_count) * 8.0 / 1024.0 AS DECIMAL(12,2))    AS ReservadoMB,
    CAST(SUM(ps.used_page_count) * 8.0 / 1024.0 AS DECIMAL(12,2))        AS UsadoMB
FROM sys.tables t
INNER JOIN sys.indexes i ON t.object_id = i.object_id
INNER JOIN sys.dm_db_partition_stats ps ON i.object_id = ps.object_id AND i.index_id = ps.index_id
WHERE t.name IN (N'Libros', N'Inventarios', N'SolicitudesProcesadas')
GROUP BY t.name
ORDER BY UsadoMB DESC;
GO
