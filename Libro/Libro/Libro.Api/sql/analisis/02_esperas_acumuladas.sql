-- ============================================================================
-- sql/analisis/02_esperas_acumuladas.sql
-- Rol: Laptop 2 (Análisis SQL post-corrida)
-- Propósito: Medir los principales cuellos de botella en SQL Server mediante
--            sys.dm_os_wait_stats (WRITELOG, PAGELATCH_EX, LCK_M_*, CPU, Red).
-- ============================================================================

SET NOCOUNT ON;
GO

WITH EsperasFiltradas AS
(
    SELECT
        wait_type,
        waiting_tasks_count,
        wait_time_ms,
        signal_wait_time_ms,
        wait_time_ms - signal_wait_time_ms AS resource_wait_time_ms,
        max_wait_time_ms
    FROM sys.dm_os_wait_stats
    WHERE wait_time_ms > 0
      AND wait_type NOT IN (
          N'BROKER_EVENTHANDLER', N'BROKER_RECEIVE_WAITFOR', N'BROKER_TASK_STOP',
          N'BROKER_TO_FLUSH', N'BROKER_TRANSMITTER', N'CHECKPOINT_QUEUE',
          N'CHKPT', N'CLR_AUTO_EVENT', N'CLR_MANUAL_EVENT', N'CLR_SEMAPHORE',
          N'DIRTY_PAGE_POLL', N'DISPATCHER_QUEUE_SEMAPHORE', N'EXECSYNC',
          N'FSAGENT', N'FT_IFTS_SCHEDULER_IDLE_WAIT', N'FT_IFTSHC_MUTEX',
          N'HADR_FILESTREAM_IOMGR_IOCOMPLETION', N'LAZYWRITER_SLEEP',
          N'LOGMGR_QUEUE', N'MEMORY_ALLOCATION_EXT', N'ONDEMAND_TASK_QUEUE',
          N'PARALLEL_REDO_DRAIN_WORKER', N'PARALLEL_REDO_LOG_CACHE',
          N'PARALLEL_REDO_TRAN_LIST', N'PARALLEL_REDO_WORKER_SYNC',
          N'PARALLEL_REDO_WORKER_WAIT_WORK', N'PREEMPTIVE_OS_FLUSHFILEBUFFERS',
          N'QDS_ASYNC_QUEUE', N'QDS_CLEANUP_STALE_QUERIES_TASK_MAIN_LOOP_SLEEP',
          N'QDS_PERSIST_TASK_MAIN_LOOP_SLEEP', N'QDS_SHUTDOWN_QUEUE',
          N'REDO_THREAD_PENDING_WORK', N'REQUEST_FOR_DEADLOCK_SEARCH',
          N'RESOURCE_QUEUE', N'SERVER_IDLE_CHECK', N'SLEEP_BPOOL_FLUSH',
          N'SLEEP_DBSTARTUP', N'SLEEP_DCOMSTARTUP', N'SLEEP_MASTERDBREADY',
          N'SLEEP_MASTERMDREADY', N'SLEEP_MASTERUPGRADED', N'SLEEP_MSDBSTARTUP',
          N'SLEEP_SYSTEMTASK', N'SLEEP_TASK', N'SLEEP_TEMPDBSTARTUP',
          N'SNI_HTTP_ACCEPT', N'SOS_WORK_DISPATCHER', N'SP_SERVER_DIAGNOSTICS_SLEEP',
          N'SQLTRACE_BUFFER_FLUSH', N'SQLTRACE_INCREMENTAL_FLUSH_SLEEP',
          N'SQLTRACE_WAIT_ENTRIES', N'UCS_SESSION_REGISTRATION',
          N'WAIT_XTP_CKPT_CLOSE', N'WAIT_XTP_HOST_WAIT', N'WAIT_XTP_OFFLINE_CKPT_NEW_LOG',
          N'WAIT_XTP_RECOVERY', N'WAITFOR', N'WAITFOR_TASKSHUTDOWN',
          N'XE_DISPATCHER_JOIN', N'XE_DISPATCHER_WAIT', N'XE_LIVE_TARGET_TVF',
          N'XE_TIMER_EVENT'
      )
),
TotalEsperas AS
(
    SELECT SUM(wait_time_ms) AS TotalWaitMs FROM EsperasFiltradas
)
SELECT TOP 20
    e.wait_type                                                             AS TipoEspera,
    e.waiting_tasks_count                                                   AS CantidadTareas,
    e.wait_time_ms                                                          AS EsperaTotalMs,
    e.resource_wait_time_ms                                                 AS EsperaRecursoMs,
    e.signal_wait_time_ms                                                   AS EsperaSenalCpuMs,
    e.max_wait_time_ms                                                      AS EsperaMaxMs,
    CAST(100.0 * e.wait_time_ms / NULLIF(t.TotalWaitMs, 0) AS DECIMAL(5,2)) AS PorcentajeTotal,
    CAST(1.0 * e.wait_time_ms / NULLIF(e.waiting_tasks_count, 0) AS DECIMAL(10,2)) AS PromedioMsPorEspera
FROM EsperasFiltradas e
CROSS JOIN TotalEsperas t
ORDER BY e.wait_time_ms DESC;
GO
