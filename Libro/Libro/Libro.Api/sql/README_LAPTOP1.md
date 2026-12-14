# Guía de configuración para Laptop 1 (Servidor — `192.168.12.124`)

Entregado por: **Laptop 2 (Base de Datos y Análisis SQL)**

Sigue estos pasos en orden en la **Laptop 1** para dejar listos SQL Server y `Libro.Api` antes de las pruebas de carga.

---

## Paso 1: Habilitar TCP/IP (puerto 1433) y Autenticación Mixta en SQL Server
1. Abre **SQL Server Configuration Manager** → *SQL Server Network Configuration* → *Protocols for [tu instancia]*.
2. Haz clic derecho en **TCP/IP** → **Enable**.
3. En **TCP/IP → Properties → IP Addresses → IPAll**:
   - Borra cualquier valor en `TCP Dynamic Ports`.
   - Escribe `1433` en `TCP Port`.
4. Abre **SSMS** → Clic derecho en el servidor → *Properties* → *Security* → marca **SQL Server and Windows Authentication mode**.
5. Reinicia el servicio de SQL Server desde *Services* (`services.msc`).

---

## Paso 2: Ejecutar los scripts SQL entregados por Laptop 2
Abre PowerShell en la carpeta raíz de `Libro.Api` (cambia la contraseña dentro de `sql\03_crear_login_api.sql` antes de correrlo):

```powershell
sqlcmd -S "localhost" -E -i ".\sql\01_crear_bd_y_config.sql"
sqlcmd -S "localhost" -E -d "LibroDBAPI" -i ".\sql\02_crear_tablas_e_indices.sql"
sqlcmd -S "localhost" -E -i ".\sql\03_crear_login_api.sql"
```

*(Si tu instancia es SQLEXPRESS, cambia `-S "localhost"` por `-S "localhost\SQLEXPRESS"`).*

---

## Paso 3: Abrir puertos en el Firewall de Windows (PowerShell como Administrador)
```powershell
New-NetFirewallRule -DisplayName "SQL Server 1433 LAN" -Direction Inbound -Protocol TCP -LocalPort 1433 -Action Allow -Profile Private,Domain
New-NetFirewallRule -DisplayName "Libro.Api 5000 LAN" -Direction Inbound -Protocol TCP -LocalPort 5000 -Action Allow -Profile Private,Domain
```

---

## Paso 4: Ejecutar `Libro.Api` en modo `Release` escuchando en `0.0.0.0:5000`
```powershell
$env:ASPNETCORE_ENVIRONMENT="Production"
$env:ConnectionStrings__LibrosConnection="Server=localhost,1433;Database=LibroDBAPI;User Id=api_libro_user;Password=<TU_PASSWORD>;TrustServerCertificate=True;Max Pool Size=300;Connect Timeout=30;"
dotnet publish -c Release -o .\publish
.\publish\Libro.Api.exe --urls "http://0.0.0.0:5000"
```

Cuando termines estos 4 pasos, avisa a **Laptop 2** para que ejecute `.\scripts\verificar_servidor.ps1` y confirme conectividad completa.
