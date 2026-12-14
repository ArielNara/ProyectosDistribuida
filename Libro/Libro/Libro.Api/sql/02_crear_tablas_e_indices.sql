-- ============================================================================
-- 02_crear_tablas_e_indices.sql
-- Rol: Laptop 2 (Arquitecto de Base de Datos)
-- Base de datos objetivo: LibroDBAPI
-- Propósito: Crear/ajustar tablas Libros, Inventarios y SolicitudesProcesadas
--            con tipos acotados, FK, restricción UNIQUE en Isbn e índices.
-- ============================================================================

USE [LibroDBAPI];
GO

SET NOCOUNT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

-- Detectar versión mayor de SQL Server (15 = SQL Server 2019+)
-- para aplicar OPTIMIZE_FOR_SEQUENTIAL_KEY donde sea soportado.
DECLARE @MajorVersion int = CAST(SERVERPROPERTY('ProductMajorVersion') AS int);
PRINT N'SQL Server ProductMajorVersion detectado: ' + CAST(@MajorVersion AS nvarchar(10));

-- ============================================================================
-- 1. TABLA dbo.Libros
-- ============================================================================
IF OBJECT_ID(N'dbo.Libros', N'U') IS NULL
BEGIN
    PRINT N'Creando tabla dbo.Libros...';
    CREATE TABLE dbo.Libros
    (
        IdLibro       INT            IDENTITY(1,1) NOT NULL,
        Titulo        NVARCHAR(100)  NOT NULL,
        Autor         NVARCHAR(150)  NOT NULL,
        Isbn          VARCHAR(32)    NOT NULL,
        Precio        DECIMAL(18,2)  NOT NULL,
        Estado        BIT            NOT NULL CONSTRAINT DF_Libros_Estado DEFAULT (1),
        FechaCreacion DATETIME2(3)   NOT NULL CONSTRAINT DF_Libros_FechaCreacion DEFAULT (SYSUTCDATETIME()),

        CONSTRAINT PK_Libros PRIMARY KEY CLUSTERED (IdLibro),
        CONSTRAINT CK_Libros_Precio CHECK (Precio >= 0)
    );
END
ELSE
BEGIN
    PRINT N'Tabla dbo.Libros ya existe. Verificando columnas y longitudes...';

    -- Si venía de EF Core EnsureCreatedAsync(), Autor e Isbn eran NVARCHAR(MAX).
    -- Se acotan para permitir el índice UNIQUE sobre Isbn y ahorrar memoria/disco.
    ALTER TABLE dbo.Libros ALTER COLUMN Titulo NVARCHAR(100) NOT NULL;
    ALTER TABLE dbo.Libros ALTER COLUMN Autor  NVARCHAR(150) NOT NULL;
    ALTER TABLE dbo.Libros ALTER COLUMN Isbn   VARCHAR(32)   NOT NULL;

    IF COL_LENGTH(N'dbo.Libros', N'FechaCreacion') IS NULL
    BEGIN
        ALTER TABLE dbo.Libros
            ADD FechaCreacion DATETIME2(3) NOT NULL
            CONSTRAINT DF_Libros_FechaCreacion DEFAULT (SYSUTCDATETIME());
    END
END
GO

-- Restricción UNIQUE en Isbn (protección a nivel de BD contra duplicados)
IF NOT EXISTS (
    SELECT 1
    FROM sys.indexes
    WHERE object_id = OBJECT_ID(N'dbo.Libros')
      AND name = N'UQ_Libros_Isbn'
)
BEGIN
    PRINT N'Creando índice único UQ_Libros_Isbn...';
    ALTER TABLE dbo.Libros
        ADD CONSTRAINT UQ_Libros_Isbn UNIQUE NONCLUSTERED (Isbn);
END
GO

-- ============================================================================
-- 2. TABLA dbo.Inventarios
-- ============================================================================
IF OBJECT_ID(N'dbo.Inventarios', N'U') IS NULL
BEGIN
    PRINT N'Creando tabla dbo.Inventarios...';
    CREATE TABLE dbo.Inventarios
    (
        IdInventario       INT            IDENTITY(1,1) NOT NULL,
        IdLibro            INT            NOT NULL,
        Stock              INT            NOT NULL,
        StockMinimo        INT            NOT NULL CONSTRAINT DF_Inventarios_StockMinimo DEFAULT (0),
        Ubicacion          NVARCHAR(100)  NULL,
        FechaActualizacion DATETIME2(3)   NOT NULL CONSTRAINT DF_Inventarios_Fecha DEFAULT (SYSUTCDATETIME()),

        CONSTRAINT PK_Inventarios PRIMARY KEY CLUSTERED (IdInventario),
        CONSTRAINT FK_Inventarios_Libros FOREIGN KEY (IdLibro) REFERENCES dbo.Libros (IdLibro),
        CONSTRAINT CK_Inventarios_Stock CHECK (Stock >= 0),
        CONSTRAINT CK_Inventarios_StockMinimo CHECK (StockMinimo >= 0)
    );
END
ELSE
BEGIN
    PRINT N'Tabla dbo.Inventarios ya existe. Verificando columnas unificadas...';

    IF COL_LENGTH(N'dbo.Inventarios', N'StockMinimo') IS NULL
    BEGIN
        ALTER TABLE dbo.Inventarios
            ADD StockMinimo INT NOT NULL
            CONSTRAINT DF_Inventarios_StockMinimo DEFAULT (0);
    END

    IF COL_LENGTH(N'dbo.Inventarios', N'Ubicacion') IS NULL
    BEGIN
        IF COL_LENGTH(N'dbo.Inventarios', N'UbicacionPasillo') IS NOT NULL
        BEGIN
            IF EXISTS (
                SELECT 1
                FROM sys.indexes
                WHERE object_id = OBJECT_ID(N'dbo.Inventarios')
                  AND name = N'IX_Inventarios_IdLibro'
            )
            BEGIN
                DROP INDEX IX_Inventarios_IdLibro ON dbo.Inventarios;
            END

            EXEC sp_rename N'dbo.Inventarios.UbicacionPasillo', N'Ubicacion', N'COLUMN';
            ALTER TABLE dbo.Inventarios ALTER COLUMN Ubicacion NVARCHAR(100) NULL;
        END
        ELSE
        BEGIN
            ALTER TABLE dbo.Inventarios ADD Ubicacion NVARCHAR(100) NULL;
        END
    END
    ELSE
    BEGIN
        ALTER TABLE dbo.Inventarios ALTER COLUMN Ubicacion NVARCHAR(100) NULL;
    END

    IF COL_LENGTH(N'dbo.Inventarios', N'FechaActualizacion') IS NULL
    BEGIN
        ALTER TABLE dbo.Inventarios
            ADD FechaActualizacion DATETIME2(3) NOT NULL
            CONSTRAINT DF_Inventarios_Fecha DEFAULT (SYSUTCDATETIME());
    END

    IF NOT EXISTS (
        SELECT 1
        FROM sys.foreign_keys
        WHERE name = N'FK_Inventarios_Libros'
          AND parent_object_id = OBJECT_ID(N'dbo.Inventarios')
    )
    BEGIN
        ALTER TABLE dbo.Inventarios
            ADD CONSTRAINT FK_Inventarios_Libros FOREIGN KEY (IdLibro) REFERENCES dbo.Libros (IdLibro);
    END
END
GO

-- Índice sobre la FK IdLibro: evita table scans en consultas y reduce contención de locks
IF NOT EXISTS (
    SELECT 1
    FROM sys.indexes
    WHERE object_id = OBJECT_ID(N'dbo.Inventarios')
      AND name = N'IX_Inventarios_IdLibro'
)
BEGIN
    PRINT N'Creando índice IX_Inventarios_IdLibro...';
    CREATE NONCLUSTERED INDEX IX_Inventarios_IdLibro
        ON dbo.Inventarios (IdLibro)
        INCLUDE (Stock, StockMinimo, Ubicacion);
END
GO

-- ============================================================================
-- 3. TABLA dbo.SolicitudesProcesadas (Idempotencia)
-- ============================================================================
IF OBJECT_ID(N'dbo.SolicitudesProcesadas', N'U') IS NULL
BEGIN
    PRINT N'Creando tabla dbo.SolicitudesProcesadas...';
    CREATE TABLE dbo.SolicitudesProcesadas
    (
        IdempotencyKey      VARCHAR(100)  NOT NULL,
        Endpoint            VARCHAR(100)  NOT NULL,
        RequestHash         CHAR(64)      NOT NULL,
        StatusCode          INT           NOT NULL,
        ResponseBody        NVARCHAR(MAX) NULL,
        EstadoProcesamiento TINYINT       NOT NULL CONSTRAINT DF_Solicitudes_Estado DEFAULT (0),
        -- 0 = EnProceso, 1 = Completado, 2 = Fallido
        FechaCreacion       DATETIME2(3)  NOT NULL CONSTRAINT DF_Solicitudes_Fecha DEFAULT (SYSUTCDATETIME()),

        CONSTRAINT PK_SolicitudesProcesadas PRIMARY KEY CLUSTERED (IdempotencyKey),
        CONSTRAINT CK_Solicitudes_Estado CHECK (EstadoProcesamiento IN (0, 1, 2))
    );
END
ELSE
BEGIN
    PRINT N'Tabla dbo.SolicitudesProcesadas ya existe.';
END
GO

IF NOT EXISTS (
    SELECT 1
    FROM sys.indexes
    WHERE object_id = OBJECT_ID(N'dbo.SolicitudesProcesadas')
      AND name = N'IX_SolicitudesProcesadas_Fecha'
)
BEGIN
    PRINT N'Creando índice IX_SolicitudesProcesadas_Fecha...';
    CREATE NONCLUSTERED INDEX IX_SolicitudesProcesadas_Fecha
        ON dbo.SolicitudesProcesadas (FechaCreacion);
END
GO

-- ============================================================================
-- 4. OPTIMIZE_FOR_SEQUENTIAL_KEY en PKs IDENTITY (SQL Server 2019 / v15+)
--    Mitiga contención PAGELATCH_EX en la última página bajo 100-200 VUs.
-- ============================================================================
IF CAST(SERVERPROPERTY('ProductMajorVersion') AS int) >= 15
BEGIN
    PRINT N'Aplicando OPTIMIZE_FOR_SEQUENTIAL_KEY = ON en PK_Libros y PK_Inventarios...';
    ALTER INDEX PK_Libros ON dbo.Libros SET (OPTIMIZE_FOR_SEQUENTIAL_KEY = ON);
    ALTER INDEX PK_Inventarios ON dbo.Inventarios SET (OPTIMIZE_FOR_SEQUENTIAL_KEY = ON);
END
GO

-- Resumen de verificación del esquema creado
SELECT
    t.name AS Tabla,
    i.name AS Indice,
    i.type_desc AS TipoIndice,
    i.is_primary_key AS EsPK,
    i.is_unique AS EsUnique
FROM sys.tables t
INNER JOIN sys.indexes i ON t.object_id = i.object_id
WHERE t.name IN (N'Libros', N'Inventarios', N'SolicitudesProcesadas')
  AND i.name IS NOT NULL
ORDER BY t.name, i.is_primary_key DESC, i.name;
GO
