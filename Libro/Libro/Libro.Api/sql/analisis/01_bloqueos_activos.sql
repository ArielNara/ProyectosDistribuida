-- ============================================================================
-- sql/analisis/01_bloqueos_activos.sql
-- Rol: Laptop 2 (Análisis SQL en tiempo real)
-- Propósito: Inspeccionar sesiones activas, cadenas de bloqueo (blocking_session_id)
--            y locks retenidos/esperados sobre LibroDBAPI durante pruebas de carga.
-- ============================================================================

USE [LibroDBAPI];
GO

SET NOCOUNT ON;
SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;
GO

-- 1. Solicitudes activas y bloqueos en curso
SELECT
    SYSUTCDATETIME()                   AS TimestampUTC,
    r.session_id                       AS SessionId,
    r.blocking_session_id              AS BloqueadoPor,
    r.status                           AS Estado,
    r.command                          AS Comando,
    r.wait_type                        AS TipoEspera,
    r.wait_time                        AS TiempoEsperaMs,
    r.wait_resource                    AS RecursoEspera,
    r.cpu_time                         AS CpuMs,
    r.total_elapsed_time               AS DuracionMs,
    r.reads                            AS Lecturas,
    r.writes                           AS Escrituras,
    r.logical_reads                    AS LecturasLogicas,
    DB_NAME(r.database_id)             AS BaseDatos,
    SUBSTRING(
        st.text,
        (r.statement_start_offset / 2) + 1,
        ((CASE r.statement_end_offset
              WHEN -1 THEN DATALENGTH(st.text)
              ELSE r.statement_end_offset
          END - r.statement_start_offset) / 2) + 1
    )                                  AS SentenciaSQL
FROM sys.dm_exec_requests r
CROSS APPLY sys.dm_exec_sql_text(r.sql_handle) st
WHERE r.session_id <> @@SPID
  AND r.session_id > 50
ORDER BY r.blocking_session_id DESC, r.wait_time DESC;
GO

-- 2. Detalle de locks actuales en LibroDBAPI (agrupados por tabla, modo y estado)
SELECT
    OBJECT_NAME(p.object_id)           AS Tabla,
    tl.resource_type                   AS TipoRecurso,
    tl.request_mode                    AS ModoLock,
    tl.request_status                  AS EstadoLock,
    COUNT(*)                           AS CantidadLocks
FROM sys.dm_tran_locks tl
LEFT JOIN sys.partitions p
    ON tl.resource_associated_entity_id = p.hobt_id
WHERE tl.resource_database_id = DB_ID(N'LibroDBAPI')
  AND tl.request_session_id <> @@SPID
GROUP BY OBJECT_NAME(p.object_id), tl.resource_type, tl.request_mode, tl.request_status
ORDER BY CantidadLocks DESC;
GO
