-- ============================================================================
-- 01_crear_bd_y_config.sql
-- Rol: Laptop 2 (Arquitecto de Base de Datos)
-- Ejecutar en: Laptop 1 (Servidor SQL Server) y Laptop 2 (LocalDB desarrollo)
-- Propósito: Crear la base de datos LibroDBAPI y optimizarla para carga masiva
-- ============================================================================

SET NOCOUNT ON;
GO

IF DB_ID(N'LibroDBAPI') IS NULL
BEGIN
    PRINT N'Creando base de datos LibroDBAPI...';
    CREATE DATABASE [LibroDBAPI];
END
ELSE
BEGIN
    PRINT N'La base de datos LibroDBAPI ya existe.';
END
GO

-- Usar modelo de recuperación SIMPLE para evitar crecimiento descontrolado
-- del transaction log (.ldf) durante pruebas de 100.000 y 1.000.000 de filas
-- y permitir minimal logging en operaciones SqlBulkCopy cuando aplica.
ALTER DATABASE [LibroDBAPI] SET RECOVERY SIMPLE WITH NO_WAIT;
GO

-- Read Committed Snapshot Isolation (RCSI): reduce bloqueos de lectura-escritura
-- sin cambiar el nivel de aislamiento por defecto de las sesiones.
-- NOTA: Si desean observar bloqueos lectores-escritores puros en alguna corrida,
-- se puede desactivar temporalmente con OFF.
ALTER DATABASE [LibroDBAPI] SET READ_COMMITTED_SNAPSHOT ON WITH ROLLBACK IMMEDIATE;
GO

-- Ajustar autogrowth para evitar pausas frecuentes por crecimiento de 8 MB / 10%.
-- Se hace dinámicamente sobre los archivos lógicos reales de la BD para que
-- funcione tanto en SQL Server completo (Laptop 1) como en LocalDB (Laptop 2).
USE [LibroDBAPI];
GO

DECLARE @DataFile sysname;
DECLARE @LogFile  sysname;
DECLARE @Sql      nvarchar(MAX);

SELECT TOP 1 @DataFile = name FROM sys.database_files WHERE type = 0;
SELECT TOP 1 @LogFile  = name FROM sys.database_files WHERE type = 1;

IF @DataFile IS NOT NULL
BEGIN
    SET @Sql = N'ALTER DATABASE [LibroDBAPI] MODIFY FILE (NAME = N''' + @DataFile + N''', FILEGROWTH = 128MB);';
    EXEC sp_executesql @Sql;
END

IF @LogFile IS NOT NULL
BEGIN
    SET @Sql = N'ALTER DATABASE [LibroDBAPI] MODIFY FILE (NAME = N''' + @LogFile + N''', FILEGROWTH = 128MB);';
    EXEC sp_executesql @Sql;
END
GO

SELECT
    name AS NombreBD,
    recovery_model_desc AS ModeloRecuperacion,
    is_read_committed_snapshot_on AS RCSI_Activo,
    compatibility_level AS NivelCompatibilidad
FROM sys.databases
WHERE name = N'LibroDBAPI';
GO
