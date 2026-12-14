-- ============================================================================
-- 03_crear_login_api.sql
-- Rol: Laptop 2 (Arquitecto de Base de Datos)
-- Ejecutar en: Laptop 1 (Servidor SQL Server) con cuenta sysadmin (sa / Windows Admin)
-- Propósito: Crear el login SQL dedicado para Libro.Api y para monitoreo DMV
--            desde Laptop 2.
--
-- IMPORTANTE: Cambiar 'CambiarPorClaveSegura2026!' por la contraseña acordada
--             con el administrador de Laptop 1 antes de ejecutar.
-- ============================================================================

USE [master];
GO

IF NOT EXISTS (SELECT 1 FROM sys.server_principals WHERE name = N'api_libro_user')
BEGIN
    PRINT N'Creando login SQL api_libro_user...';
    CREATE LOGIN [api_libro_user]
        WITH PASSWORD = N'CambiarPorClaveSegura2026!',
             DEFAULT_DATABASE = [LibroDBAPI],
             CHECK_EXPIRATION = OFF,
             CHECK_POLICY = ON;
END
ELSE
BEGIN
    PRINT N'El login api_libro_user ya existe.';
END
GO

-- Permisos de monitoreo DMV para que Laptop 2 pueda consultar bloqueos,
-- wait_stats y query_stats remotamente durante las pruebas de carga.
GRANT VIEW SERVER STATE TO [api_libro_user];
GO

USE [LibroDBAPI];
GO

IF NOT EXISTS (SELECT 1 FROM sys.database_principals WHERE name = N'api_libro_user')
BEGIN
    PRINT N'Creando usuario api_libro_user en LibroDBAPI...';
    CREATE USER [api_libro_user] FOR LOGIN [api_libro_user];
END
GO

-- Roles necesarios para inserciones individuales, SqlBulkCopy y limpieza entre corridas
ALTER ROLE [db_datareader] ADD MEMBER [api_libro_user];
ALTER ROLE [db_datawriter] ADD MEMBER [api_libro_user];
-- Necesario si Laptop 2 ejecuta TRUNCATE / DBCC CHECKIDENT entre corridas de prueba:
ALTER ROLE [db_ddladmin]   ADD MEMBER [api_libro_user];
GO

PRINT N'Login y permisos configurados correctamente para api_libro_user.';
GO
