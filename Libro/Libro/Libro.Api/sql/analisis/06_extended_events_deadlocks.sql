-- ============================================================================
-- sql/analisis/06_extended_events_deadlocks.sql
-- Rol: Laptop 2 (Captura de deadlocks 1205 y sentencias lentas > 500 ms)
-- Ejecutar en: Laptop 1 (Servidor SQL Server) con cuenta sysadmin.
-- Propósito: Crear e iniciar una sesión Extended Events liviana en ring_buffer
--            (sin requerir rutas fijas en disco) para auditar deadlocks y picos.
-- ============================================================================

USE [master];
GO

-- Eliminar sesión previa si existe
IF EXISTS (SELECT 1 FROM sys.server_event_sessions WHERE name = N'MonitorCargaGrupo2')
BEGIN
    ALTER EVENT SESSION [MonitorCargaGrupo2] ON SERVER STATE = STOP;
    DROP EVENT SESSION [MonitorCargaGrupo2] ON SERVER;
END
GO

CREATE EVENT SESSION [MonitorCargaGrupo2] ON SERVER
ADD EVENT sqlserver.xml_deadlock_report,
ADD EVENT sqlserver.sql_statement_completed
(
    ACTION (sqlserver.session_id, sqlserver.sql_text, sqlserver.database_name)
    WHERE (
        sqlserver.database_name = N'LibroDBAPI'
        AND duration > 500000 -- > 500 ms (en microsegundos)
    )
),
ADD EVENT sqlserver.rpc_completed
(
    ACTION (sqlserver.session_id, sqlserver.sql_text, sqlserver.database_name)
    WHERE (
        sqlserver.database_name = N'LibroDBAPI'
        AND duration > 500000 -- > 500 ms
    )
)
ADD TARGET package0.ring_buffer
(
    SET max_memory = 16384 -- 16 MB en memoria
)
WITH (
    MAX_MEMORY = 16384 KB,
    EVENT_RETENTION_MODE = ALLOW_SINGLE_EVENT_LOSS,
    MAX_DISPATCH_LATENCY = 5 SECONDS,
    STARTUP_STATE = OFF
);
GO

-- Iniciar la sesión de monitoreo
ALTER EVENT SESSION [MonitorCargaGrupo2] ON SERVER STATE = START;
PRINT N'Sesión Extended Events [MonitorCargaGrupo2] iniciada.';
GO

-- ============================================================================
-- CONSULTA DE LECTURA (ejecutar al finalizar la corrida de carga)
-- ============================================================================
/*
;WITH EventData AS
(
    SELECT CAST(xet.target_data AS XML) AS TargetXml
    FROM sys.dm_xe_session_targets xet
    INNER JOIN sys.dm_xe_sessions xes ON xes.address = xet.event_session_address
    WHERE xes.name = N'MonitorCargaGrupo2'
      AND xet.target_name = N'ring_buffer'
)
SELECT
    n.value('@name', 'nvarchar(100)')                                AS Evento,
    n.value('@timestamp', 'datetime2(3)')                            AS TimestampUTC,
    n.value('(data[@name="duration"]/value)[1]', 'bigint') / 1000.0  AS DuracionMs,
    n.value('(action[@name="session_id"]/value)[1]', 'int')          AS SessionId,
    LEFT(n.value('(action[@name="sql_text"]/value)[1]', 'nvarchar(max)'), 300) AS SqlText,
    n.query('(data[@name="xml_report"]/value/deadlock)[1]')          AS DeadlockXml
FROM EventData
CROSS APPLY TargetXml.nodes('RingBufferTarget/event') AS t(n)
ORDER BY TimestampUTC DESC;

-- Para detenerla al terminar todas las pruebas:
-- ALTER EVENT SESSION [MonitorCargaGrupo2] ON SERVER STATE = STOP;
*/
