-- ============================================================================
-- sql/analisis/03_consultas_costosas.sql
-- Rol: Laptop 2 (Análisis SQL post-corrida)
-- Propósito: Identificar las consultas más costosas en LibroDBAPI por tiempo
--            total, CPU, escrituras lógicas y frecuencia de ejecución.
-- ============================================================================

USE [LibroDBAPI];
GO

SET NOCOUNT ON;
GO

SELECT TOP 20
    qs.execution_count                                            AS Ejecuciones,
    CAST(qs.total_elapsed_time / 1000.0 AS DECIMAL(14,2))         AS DuracionTotalMs,
    CAST((qs.total_elapsed_time / NULLIF(qs.execution_count, 0)) / 1000.0 AS DECIMAL(12,2)) AS DuracionPromMs,
    CAST(qs.max_elapsed_time / 1000.0 AS DECIMAL(12,2))           AS DuracionMaxMs,
    CAST(qs.total_worker_time / 1000.0 AS DECIMAL(14,2))          AS CpuTotalMs,
    CAST((qs.total_worker_time / NULLIF(qs.execution_count, 0)) / 1000.0 AS DECIMAL(12,2))  AS CpuPromMs,
    qs.total_logical_reads                                        AS LecturasLogicasTotal,
    qs.total_logical_writes                                       AS EscriturasLogicasTotal,
    qs.last_execution_time                                        AS UltimaEjecucion,
    LEFT(
        LTRIM(RTRIM(
            REPLACE(REPLACE(
                SUBSTRING(
                    st.text,
                    (qs.statement_start_offset / 2) + 1,
                    ((CASE qs.statement_end_offset
                          WHEN -1 THEN DATALENGTH(st.text)
                          ELSE qs.statement_end_offset
                      END - qs.statement_start_offset) / 2) + 1
                ),
            CHAR(13), ' '), CHAR(10), ' ')
        )),
        250
    )                                                             AS SentenciaSQL
FROM sys.dm_exec_query_stats qs
CROSS APPLY sys.dm_exec_sql_text(qs.sql_handle) st
WHERE st.dbid = DB_ID(N'LibroDBAPI')
   OR st.text LIKE N'%Libros%'
   OR st.text LIKE N'%Inventarios%'
   OR st.text LIKE N'%SolicitudesProcesadas%'
ORDER BY qs.total_elapsed_time DESC;
GO
