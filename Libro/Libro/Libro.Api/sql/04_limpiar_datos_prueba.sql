-- ============================================================================
-- 04_limpiar_datos_prueba.sql
-- Rol: Laptop 2 (Arquitecto de Base de Datos)
-- Propósito: Reiniciar las tablas entre corridas de pruebas (10k, 100k, 1M)
--            y limpiar los contadores de wait_stats para mediciones limpias.
-- ADVERTENCIA: Elimina TODOS los registros de Inventarios, Libros y
--              SolicitudesProcesadas.
-- ============================================================================

USE [LibroDBAPI];
GO

SET NOCOUNT ON;
GO

PRINT N'Iniciando limpieza de tablas de prueba...';

-- 1. Primero tabla hija (Inventarios) por restricción FK_Inventarios_Libros
TRUNCATE TABLE dbo.Inventarios;

-- 2. Tabla de idempotencia
TRUNCATE TABLE dbo.SolicitudesProcesadas;

-- 3. Tabla padre (Libros): no permite TRUNCATE directo mientras exista la FK,
--    por lo que se usa DELETE + reinicio de IDENTITY.
DELETE FROM dbo.Libros;
DBCC CHECKIDENT (N'dbo.Libros', RESEED, 0);
GO

-- 4. Opcional: limpiar wait_stats acumulados (requiere permisos VIEW SERVER STATE / sysadmin)
BEGIN TRY
    DBCC SQLPERF ('sys.dm_os_wait_stats', CLEAR);
    PRINT N'Contadores sys.dm_os_wait_stats reiniciados.';
END TRY
BEGIN CATCH
    PRINT N'Aviso: No se pudo limpiar sys.dm_os_wait_stats (requiere sysadmin). Error: ' + ERROR_MESSAGE();
END CATCH
GO

-- 5. Actualizar estadísticas vacías y verificar conteos en 0
SELECT
    (SELECT COUNT(*) FROM dbo.Libros)                AS TotalLibros,
    (SELECT COUNT(*) FROM dbo.Inventarios)           AS TotalInventarios,
    (SELECT COUNT(*) FROM dbo.SolicitudesProcesadas) AS TotalSolicitudes;
GO
