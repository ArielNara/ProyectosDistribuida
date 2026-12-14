<#
.SYNOPSIS
    Script autónomo universal para las 6 laptops LAN (L1..L6) — Sistemas Distribuidos Grupo 2.
    IMPORTANTE: NO modifica la configuración de red ni las IPs de Windows.
.DESCRIPTION
    1. Detecta la IPv4 LAN activa con Get-NetIPAddress (ignorando Loopback, vEthernet, WSL, VMware, VirtualBox y 169.254.*).
    2. Autoidentifica el rol (L1..L6) desde el Device Name de Antigravity (%APPDATA%\Antigravity o %USERPROFILE%\.antigravity)
       o desde $env:COMPUTERNAME (o mediante el parámetro opcional -Rol).
    3. Sincroniza su IP en ips_red_lan.json usando git pull / commit / push con reintentos ante colisiones.
    4. Ejecuta la configuración autónoma según el rol:
       - L1: Firewall (1433, 5000), scripts SQL, appsettings.Production.json, build Release y arranque de Libro.Api (:5000) + /health.
       - L6: Firewall (5001), appsettings.Production.json, build Release, arranque de Inventario.Api (:5001) + /health y .env.local.ps1.
       - L2..L5: Verifica/instala k6 (winget), genera loadtests/k6/.env.local.ps1 y valida conectividad con Test-NetConnection hacia L1 y L6.
.EXAMPLE
    .\scripts\arranque_autonomo.ps1
    .\scripts\arranque_autonomo.ps1 -Rol L1
    .\scripts\arranque_autonomo.ps1 -Rol L3 -SkipGitSync
#>
[CmdletBinding()]
param(
    [ValidateSet('', 'L1', 'L2', 'L3', 'L4', 'L5', 'L6')]
    [string]$Rol = '',

    [string]$DbPassword = 'Distribuida2026',

    [string]$SqlServerInstance = 'localhost',

    [switch]$SkipGitSync
)

$ErrorActionPreference = "Continue"

function Write-Info([string]$Msg) { Write-Host "[INFO]  $Msg" -ForegroundColor Cyan }
function Write-Ok([string]$Msg)   { Write-Host "[OK]    $Msg" -ForegroundColor Green }
function Write-Warn([string]$Msg) { Write-Host "[WARN]  $Msg" -ForegroundColor Yellow }
function Write-Err([string]$Msg)  { Write-Host "[ERROR] $Msg" -ForegroundColor Red }

# ----------------------------------------------------------------------------
# 0. Resolver raíz del repositorio y rutas de proyectos
# ----------------------------------------------------------------------------
$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
Set-Location $RepoRoot
Write-Info "Repositorio detectado en: $RepoRoot"

$LibroApiDir = Join-Path $RepoRoot 'Libro\Libro\Libro.Api'
if (-not (Test-Path $LibroApiDir)) {
    $LibroApiDir = Join-Path $RepoRoot 'Libro\Libro.Api'
}

$InventarioApiDir = Join-Path $RepoRoot 'Inventario\Inventario\Inventario'
if (-not (Test-Path $InventarioApiDir)) {
    $InventarioApiDir = Join-Path $RepoRoot 'Inventario\Inventario.Api'
}

$SqlDir   = Join-Path $LibroApiDir 'sql'
$K6Dir    = Join-Path $RepoRoot 'loadtests\k6'
$IpsFile  = Join-Path $RepoRoot 'ips_red_lan.json'

# ----------------------------------------------------------------------------
# 1. Detección automática de IPv4 LAN activa (SOLO LECTURA, SIN MODIFICAR RED)
# ----------------------------------------------------------------------------
function Get-ActiveLanIPv4 {
    $excludedAliasPattern = '(?i)(Loopback|vEthernet|WSL|VMware|VirtualBox|Hyper-V|Docker|Tailscale|ZeroTier|Bluetooth|Npcap|TAP|WireGuard)'

    $candidates = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object {
        $_.IPAddress -notlike '127.*' -and
        $_.IPAddress -notlike '169.254.*' -and
        $_.InterfaceAlias -notmatch $excludedAliasPattern -and
        $_.AddressState -eq 'Preferred'
    }

    if (-not $candidates) {
        throw "No se detectó ninguna interfaz IPv4 LAN activa. Verifique su conexión Wi-Fi/Ethernet."
    }

    # Priorizar interfaces con puerta de enlace (DefaultGateway) activa
    $defaultRouteIfIndexes = @(
        Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue |
            Sort-Object RouteMetric, InterfaceMetric |
            Select-Object -ExpandProperty InterfaceIndex -Unique
    )

    foreach ($ifIdx in $defaultRouteIfIndexes) {
        $match = $candidates | Where-Object { $_.InterfaceIndex -eq $ifIdx } | Select-Object -First 1
        if ($match) {
            return $match
        }
    }

    # Fallback: preferir rangos privados RFC1918 (192.168.*, 10.*, 172.16-31.*)
    $rfc1918 = $candidates | Where-Object {
        $_.IPAddress -match '^(192\.168\.|10\.|172\.(1[6-9]|2[0-9]|3[0-1])\.)'
    } | Select-Object -First 1

    if ($rfc1918) { return $rfc1918 }
    return ($candidates | Select-Object -First 1)
}

# ----------------------------------------------------------------------------
# 2. Autoidentificación del rol (L1..L6)
# ----------------------------------------------------------------------------
function Resolve-LaptopRole([string]$ExplicitRole) {
    if (-not [string]::IsNullOrWhiteSpace($ExplicitRole)) {
        Write-Info "Rol especificado por parámetro: $ExplicitRole"
        return $ExplicitRole.ToUpper()
    }

    $roleRegex = '(?i)\b(L[1-6])(?:[-_\s]|$)'

    # 2a. Buscar Device Name en configuraciones de Antigravity
    $antigravityDirs = @(
        (Join-Path $env:APPDATA 'Antigravity'),
        (Join-Path $env:USERPROFILE '.antigravity')
    ) | Where-Object { $_ -and (Test-Path $_) }

    foreach ($dir in $antigravityDirs) {
        $files = Get-ChildItem -Path $dir -Recurse -File -Include '*.json', '*.toml', '*.yaml', '*.yml', '*.txt', '*.cfg' -ErrorAction SilentlyContinue |
            Where-Object { $_.Length -lt 512KB }

        foreach ($file in $files) {
            try {
                $content = Get-Content -Path $file.FullName -Raw -ErrorAction SilentlyContinue
                if (-not $content) { continue }

                # Buscar específicamente propiedades deviceName / device_name / name
                if ($content -match '(?i)"?(?:device[_-]?name|machine[_-]?name|host[_-]?name)"?\s*[:=]\s*"?([^"\r\n,}]+)"?') {
                    $deviceVal = $Matches[1].Trim()
                    if ($deviceVal -match $roleRegex) {
                        $detected = $Matches[1].ToUpper()
                        Write-Ok "Rol autodetectado desde Antigravity ($($file.Name) -> '$deviceVal'): $detected"
                        return $detected
                    }
                }
            }
            catch {
                # Continuar con el siguiente archivo
            }
        }
    }

    # 2b. Fallback: nombre del equipo Windows ($env:COMPUTERNAME)
    if ($env:COMPUTERNAME -match $roleRegex) {
        $detected = $Matches[1].ToUpper()
        Write-Ok "Rol autodetectado desde COMPUTERNAME ('$env:COMPUTERNAME'): $detected"
        return $detected
    }

    throw "No se pudo autoidentificar el rol (L1..L6) desde Antigravity ni COMPUTERNAME ('$env:COMPUTERNAME'). Ejecute con -Rol L1..L6."
}

# ----------------------------------------------------------------------------
# 3. Sincronización de ips_red_lan.json vía Git con reintentos
# ----------------------------------------------------------------------------
function Get-RoleIpKey([string]$RoleName) {
    switch ($RoleName) {
        'L1' { return 'L1_SQL_LIBRO' }
        'L6' { return 'L6_INVENTARIO' }
        default { return $RoleName }
    }
}

function Read-IpsMap {
    $map = [ordered]@{
        L1_SQL_LIBRO  = ''
        L6_INVENTARIO = ''
        L2            = ''
        L3            = ''
        L4            = ''
        L5            = ''
        updatedAt     = ''
    }

    if (Test-Path $IpsFile) {
        try {
            $json = Get-Content -Path $IpsFile -Raw | ConvertFrom-Json
            foreach ($prop in $json.PSObject.Properties) {
                $map[$prop.Name] = [string]$prop.Value
            }
        }
        catch {
            Write-Warn "No se pudo parsear ips_red_lan.json existente; se regenerará limpio."
        }
    }
    return $map
}

function Sync-IpWithGit([string]$RoleName, [string]$MyIp, [switch]$Skip) {
    $roleKey = Get-RoleIpKey $RoleName

    if ($Skip) {
        $map = Read-IpsMap
        $map[$roleKey] = $MyIp
        $map['updatedAt'] = (Get-Date).ToString('yyyy-MM-ddTHH:mm:ssK')
        $map | ConvertTo-Json -Depth 4 | Set-Content -Path $IpsFile -Encoding UTF8
        Write-Warn "SkipGitSync activo: IP guardada solo localmente en ips_red_lan.json."
        return $map
    }

    $maxAttempts = 5
    for ($attempt = 1; $attempt -le $maxAttempts; $attempt++) {
        Write-Info "Sincronizando ips_red_lan.json con Git (intento $attempt/$maxAttempts)..."

        git fetch origin main 2>&1 | Out-Null
        git pull --rebase --autostash origin main 2>&1 | Out-Null

        $map = Read-IpsMap
        $previousIp = $map[$roleKey]
        $map[$roleKey] = $MyIp
        $map['updatedAt'] = (Get-Date).ToString('yyyy-MM-ddTHH:mm:ssK')

        $map | ConvertTo-Json -Depth 4 | Set-Content -Path $IpsFile -Encoding UTF8

        if ($previousIp -eq $MyIp) {
            # Verificar si hay cambios reales en git
            $diff = git status --porcelain -- ips_red_lan.json
            if (-not $diff) {
                Write-Ok "La IP de $RoleName ($MyIp) ya estaba sincronizada en origin/main."
                return $map
            }
        }

        git add ips_red_lan.json
        git commit -m "sync(ip): registrar $RoleName ($MyIp) en ips_red_lan.json" 2>&1 | Out-Null

        $pushOutput = git push origin main 2>&1
        if ($LASTEXITCODE -eq 0) {
            Write-Ok "IP $MyIp publicada correctamente en origin/main bajo llave '$roleKey'."
            return $map
        }

        Write-Warn "Conflicto de push concurrente (otro equipo hizo push al mismo instante). Reintentando..."
        git reset --soft HEAD~1 2>&1 | Out-Null
        git checkout -- ips_red_lan.json 2>&1 | Out-Null
        Start-Sleep -Milliseconds (Get-Random -Minimum 400 -Maximum 1500)
    }

    Write-Warn "No se pudo completar git push tras $maxAttempts intentos; se continuará con la lectura actual de ips_red_lan.json."
    return (Read-IpsMap)
}

# ----------------------------------------------------------------------------
# Helpers: Firewall, Healthcheck, Env k6
# ----------------------------------------------------------------------------
function Ensure-FirewallPort([string]$DisplayName, [int]$Port) {
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator
    )
    if (-not $isAdmin) {
        Write-Warn "Sin privilegios de Administrador: omitiendo regla de Firewall para puerto $Port ($DisplayName). Ejecute PowerShell como Administrador si el puerto está bloqueado."
        return
    }

    $existing = Get-NetFirewallRule -DisplayName $DisplayName -ErrorAction SilentlyContinue
    if (-not $existing) {
        New-NetFirewallRule -DisplayName $DisplayName -Direction Inbound -Protocol TCP -LocalPort $Port -Action Allow -Profile Private,Domain,Public | Out-Null
        Write-Ok "Regla de Firewall creada: $DisplayName (TCP $Port)."
    }
    else {
        Write-Ok "Regla de Firewall ya existente: $DisplayName (TCP $Port)."
    }
}

function Wait-HealthEndpoint([string]$Url, [int]$TimeoutSeconds = 30) {
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        try {
            $resp = Invoke-RestMethod -Uri $Url -Method Get -TimeoutSec 3
            Write-Ok "Healthcheck OK en $Url -> $($resp | ConvertTo-Json -Compress)"
            return $true
        }
        catch {
            Start-Sleep -Milliseconds 800
        }
    }
    Write-Err "No se obtuvo respuesta 200 OK de $Url tras ${TimeoutSeconds}s."
    return $false
}

function Write-K6EnvFile([string]$IpL1, [string]$IpL6, [string]$ClientRole) {
    if (-not (Test-Path $K6Dir)) {
        New-Item -ItemType Directory -Path $K6Dir -Force | Out-Null
    }
    $envPath = Join-Path $K6Dir '.env.local.ps1'
    $content = @"
# Generado automáticamente por scripts/arranque_autonomo.ps1 ($(Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
`$env:BASE_URL_LIBROS = "http://${IpL1}:5000"
`$env:BASE_URL_INVENTARIO = "http://${IpL6}:5001"
`$env:CLIENT_ID = "$ClientRole"
Write-Host "[k6 ENV] CLIENT_ID=`$env:CLIENT_ID | LIBROS=`$env:BASE_URL_LIBROS | INVENTARIO=`$env:BASE_URL_INVENTARIO" -ForegroundColor Green
"@
    Set-Content -Path $envPath -Value $content -Encoding UTF8
    Write-Ok "Archivo de entorno k6 generado: $envPath"
}

function Invoke-SqlScriptsOnL1([string]$Instance) {
    if (-not (Get-Command sqlcmd -ErrorAction SilentlyContinue)) {
        Write-Warn "sqlcmd no está en PATH. Instale SQL Server Command Line Utilities o ejecute los scripts manualmente desde $SqlDir."
        return
    }

    $targetInstance = $Instance
    $probe = sqlcmd -S $targetInstance -E -Q "SELECT 1" -b 2>&1
    if ($LASTEXITCODE -ne 0 -and $targetInstance -eq 'localhost') {
        Write-Warn "No respondió 'localhost', probando 'localhost\SQLEXPRESS'..."
        $probeExpress = sqlcmd -S 'localhost\SQLEXPRESS' -E -Q "SELECT 1" -b 2>&1
        if ($LASTEXITCODE -eq 0) {
            $targetInstance = 'localhost\SQLEXPRESS'
        }
        else {
            Write-Warn "No se pudo conectar a SQL Server local con autenticación integrada (-E). Detalle: $probe"
            return
        }
    }

    Write-Info "Ejecutando scripts SQL en instancia '$targetInstance'..."
    $scripts = @(
        @{ File = '01_crear_bd_y_config.sql';      Db = $null },
        @{ File = '02_crear_tablas_e_indices.sql'; Db = 'LibroDBAPI' },
        @{ File = '03_crear_login_api.sql';        Db = $null }
    )

    foreach ($s in $scripts) {
        $fullPath = Join-Path $SqlDir $s.File
        if (-not (Test-Path $fullPath)) {
            Write-Warn "Script SQL no encontrado: $fullPath"
            continue
        }
        Write-Info "  -> Ejecutando $($s.File)..."
        if ($s.Db) {
            sqlcmd -S $targetInstance -E -d $s.Db -i $fullPath -b
        }
        else {
            sqlcmd -S $targetInstance -E -i $fullPath -b
        }
        if ($LASTEXITCODE -ne 0) {
            throw "Error ejecutando $($s.File) en $targetInstance."
        }
    }
    Write-Ok "Scripts SQL ejecutados correctamente en $targetInstance."
}

# ============================================================================
# EJECUCIÓN PRINCIPAL
# ============================================================================
$nicInfo = Get-ActiveLanIPv4
$myIp    = $nicInfo.IPAddress
Write-Ok "IPv4 LAN detectada (solo lectura): $myIp (Interfaz: $($nicInfo.InterfaceAlias))"

$detectedRole = Resolve-LaptopRole -ExplicitRole $Rol
$ipsMap       = Sync-IpWithGit -RoleName $detectedRole -MyIp $myIp -Skip:$SkipGitSync

$ipL1 = if ($ipsMap['L1_SQL_LIBRO'])  { $ipsMap['L1_SQL_LIBRO'] }  else { '127.0.0.1' }
$ipL6 = if ($ipsMap['L6_INVENTARIO']) { $ipsMap['L6_INVENTARIO'] } else { '127.0.0.1' }

Write-Info "Mapa LAN actual -> L1 (SQL + Libro.Api): $ipL1 | L6 (Inventario.Api): $ipL6"

switch ($detectedRole) {
    'L1' {
        Write-Info "=== CONFIGURANDO L1: SQL Server + Libro.Api (:5000) ==="
        Ensure-FirewallPort -DisplayName 'SQL Server 1433 LAN' -Port 1433
        Ensure-FirewallPort -DisplayName 'Libro.Api 5000 LAN'  -Port 5000

        Invoke-SqlScriptsOnL1 -Instance $SqlServerInstance

        if ($ipL6 -eq '127.0.0.1') {
            Write-Warn "L6 aún no ha registrado su IP en ips_red_lan.json. Cuando L6 ejecute este script, vuelva a correr L1 para actualizar Servicios:InventarioApi."
        }

        $prodConfigPath = Join-Path $LibroApiDir 'appsettings.Production.json'
        $prodConfig = [ordered]@{
            Logging = @{
                LogLevel = @{
                    Default               = 'Warning'
                    'Microsoft.AspNetCore' = 'Warning'
                }
            }
            AllowedHosts = '*'
            ConnectionStrings = @{
                LibrosConnection = "Server=localhost,1433;Database=LibroDBAPI;User Id=api_libro_user;Password=$DbPassword;TrustServerCertificate=True;Max Pool Size=300;Connect Timeout=30;"
            }
            Servicios = @{
                InventarioApi = "http://${ipL6}:5001"
            }
        }
        $prodConfig | ConvertTo-Json -Depth 5 | Set-Content -Path $prodConfigPath -Encoding UTF8
        Write-Ok "Generado $prodConfigPath (InventarioApi -> http://${ipL6}:5001)"

        # Detener instancia previa si existe
        Get-Process -Name 'Libro.Api' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue

        $publishDir = Join-Path $LibroApiDir 'publish'
        Write-Info "Compilando y publicando Libro.Api en modo Release..."
        dotnet publish (Join-Path $LibroApiDir 'Libro.Api.csproj') -c Release -o $publishDir
        if ($LASTEXITCODE -ne 0) { throw "Falló dotnet publish para Libro.Api." }

        # Copiar appsettings.Production.json al directorio publish
        Copy-Item -Path $prodConfigPath -Destination (Join-Path $publishDir 'appsettings.Production.json') -Force

        $exePath = Join-Path $publishDir 'Libro.Api.exe'
        $logOut  = Join-Path $publishDir 'libro_api.out.log'
        $logErr  = Join-Path $publishDir 'libro_api.err.log'

        Write-Info "Iniciando Libro.Api en segundo plano (http://0.0.0.0:5000, Production)..."
        $env:ASPNETCORE_ENVIRONMENT = 'Production'
        Start-Process -FilePath $exePath `
            -ArgumentList '--urls', 'http://0.0.0.0:5000' `
            -WorkingDirectory $publishDir `
            -RedirectStandardOutput $logOut `
            -RedirectStandardError $logErr `
            -WindowStyle Hidden

        Wait-HealthEndpoint -Url 'http://127.0.0.1:5000/health' -TimeoutSeconds 30 | Out-Null
    }

    'L6' {
        Write-Info "=== CONFIGURANDO L6: Inventario.Api (:5001) ==="
        Ensure-FirewallPort -DisplayName 'Inventario.Api 5001 LAN' -Port 5001

        if ($ipL1 -eq '127.0.0.1') {
            Write-Warn "L1 aún no ha registrado su IP en ips_red_lan.json. Ejecute este script en L1 primero."
        }

        $prodConfigPath = Join-Path $InventarioApiDir 'appsettings.Production.json'
        $prodConfig = [ordered]@{
            Logging = @{
                LogLevel = @{
                    Default               = 'Warning'
                    'Microsoft.AspNetCore' = 'Warning'
                }
            }
            AllowedHosts = '*'
            ConnectionStrings = @{
                InventarioConnection = "Server=${ipL1},1433;Database=LibroDBAPI;User Id=api_libro_user;Password=$DbPassword;TrustServerCertificate=True;Max Pool Size=300;Connect Timeout=30;"
            }
            Servicios = @{
                LibroApi = "http://${ipL1}:5000"
            }
        }
        $prodConfig | ConvertTo-Json -Depth 5 | Set-Content -Path $prodConfigPath -Encoding UTF8
        Write-Ok "Generado $prodConfigPath (SQL -> ${ipL1},1433 | LibroApi -> http://${ipL1}:5000)"

        # Detener instancia previa si existe
        Get-Process -Name 'Inventario.Api' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue

        $publishDir = Join-Path $InventarioApiDir 'publish'
        Write-Info "Compilando y publicando Inventario.Api en modo Release..."
        dotnet publish (Join-Path $InventarioApiDir 'Inventario.Api.csproj') -c Release -o $publishDir
        if ($LASTEXITCODE -ne 0) { throw "Falló dotnet publish para Inventario.Api." }

        Copy-Item -Path $prodConfigPath -Destination (Join-Path $publishDir 'appsettings.Production.json') -Force

        $exePath = Join-Path $publishDir 'Inventario.Api.exe'
        $logOut  = Join-Path $publishDir 'inventario_api.out.log'
        $logErr  = Join-Path $publishDir 'inventario_api.err.log'

        Write-Info "Iniciando Inventario.Api en segundo plano (http://0.0.0.0:5001, Production)..."
        $env:ASPNETCORE_ENVIRONMENT = 'Production'
        Start-Process -FilePath $exePath `
            -ArgumentList '--urls', 'http://0.0.0.0:5001' `
            -WorkingDirectory $publishDir `
            -RedirectStandardOutput $logOut `
            -RedirectStandardError $logErr `
            -WindowStyle Hidden

        Wait-HealthEndpoint -Url 'http://127.0.0.1:5001/health' -TimeoutSeconds 30 | Out-Null

        # Generar también .env.local.ps1 por si L6 participa como cliente k6
        Write-K6EnvFile -IpL1 $ipL1 -IpL6 $myIp -ClientRole 'L6'
    }

    default {
        Write-Info "=== CONFIGURANDO CLIENTE k6 ($detectedRole) ==="

        if (-not (Get-Command k6 -ErrorAction SilentlyContinue)) {
            Write-Warn "k6 no encontrado en PATH. Instalando con winget..."
            if (Get-Command winget -ErrorAction SilentlyContinue) {
                winget install --id Grafana.k6 --exact --accept-source-agreements --accept-package-agreements
            }
            else {
                Write-Err "winget no está disponible. Instale k6 manualmente desde https://k6.io/docs/get-started/installation/."
            }
        }
        else {
            Write-Ok "k6 detectado: $(k6 version)"
        }

        Write-K6EnvFile -IpL1 $ipL1 -IpL6 $ipL6 -ClientRole $detectedRole

        Write-Info "Validando conectividad de red hacia L1 ($ipL1) y L6 ($ipL6)..."
        $checks = @(
            @{ Host = $ipL1; Port = 1433; Desc = 'L1 SQL Server (1433)' },
            @{ Host = $ipL1; Port = 5000; Desc = 'L1 Libro.Api (5000)' },
            @{ Host = $ipL6; Port = 5001; Desc = 'L6 Inventario.Api (5001)' }
        )

        foreach ($c in $checks) {
            $res = Test-NetConnection -ComputerName $c.Host -Port $c.Port -WarningAction SilentlyContinue
            if ($res.TcpTestSucceeded) {
                Write-Ok "Conectividad TCP OK -> $($c.Desc) [$($c.Host):$($c.Port)]"
            }
            else {
                Write-Warn "Sin conexión TCP -> $($c.Desc) [$($c.Host):$($c.Port)]"
            }
        }

        Wait-HealthEndpoint -Url "http://${ipL1}:5000/health" -TimeoutSeconds 5 | Out-Null
        Wait-HealthEndpoint -Url "http://${ipL6}:5001/health" -TimeoutSeconds 5 | Out-Null

        Write-Info "Para cargar las variables y ejecutar pruebas k6:"
        Write-Host "    . .\loadtests\k6\.env.local.ps1" -ForegroundColor White
        Write-Host "    k6 run -e START_AT=`"15:30:00`" .\loadtests\k6\01_individual_libros.js" -ForegroundColor White
    }
}

Write-Ok "Arranque autónomo completado para rol $detectedRole ($myIp)."

