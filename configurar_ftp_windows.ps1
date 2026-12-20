#Requires -RunAsAdministrator
<#
 configurar_ftp_windows.ps1
 Practica 5 - Servidor FTP con IIS (FTP Service) en Windows Server
 Administracion de Sistemas - UAS Facultad de Ingenieria Mochis

 - Acceso anonimo: solo lectura en /general
 - Acceso autenticado: escritura en /general, en su carpeta de grupo y en su carpeta personal
 - Grupos: reprobados y recursadores
 - Creacion masiva de usuarios y cambio de grupo
 - Idempotente: se puede ejecutar varias veces sin romper nada
#>

$ErrorActionPreference = "Stop"

# ---------------- Configuracion ----------------
$SiteName   = "FTP_Servidor"
$FTPRoot    = "C:\FTP"
$DataDir    = Join-Path $FTPRoot "data"
$GeneralDir = Join-Path $DataDir "general"
$HomeBase   = Join-Path $FTPRoot "LocalUser"      # raiz de cada usuario (aislamiento IIS)
$PublicDir  = Join-Path $HomeBase "Public"        # raiz del usuario anonimo
$Grupos     = @("reprobados", "recursadores")
$PasvMin    = 50000
$PasvMax    = 50100

# ---------------- Utilidades ----------------
function Escribir-Mensaje {
    param([string]$Tipo, [string]$Texto)
    switch ($Tipo) {
        "OK"    { $c = "Green" }
        "ERROR" { $c = "Red" }
        "WARN"  { $c = "Yellow" }
        default { $c = "Cyan" }
    }
    Write-Host "[$Tipo] $Texto" -ForegroundColor $c
}

function Cargar-ModuloIIS {
    Import-Module WebAdministration -ErrorAction Stop
}

function Dar-Permiso {
    param([string]$Ruta, [string[]]$Reglas)
    & icacls $Ruta /grant $Reglas | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "icacls fallo en $Ruta" }
}

function Quitar-Herencia {
    param([string]$Ruta)
    & icacls $Ruta /inheritance:r | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "icacls no pudo quitar herencia en $Ruta" }
}

# Directorios virtuales de IIS: lo que cada usuario ve al hacer login (/general, /<grupo>)
$AppCmd = Join-Path $env:windir "system32\inetsrv\appcmd.exe"

function Obtener-NombreVDir {
    param([string]$Ruta)
    # C:\FTP\LocalUser\ana\general  ->  LocalUser/ana/general
    return ($Ruta.Substring($FTPRoot.Length).TrimStart('\') -replace '\\', '/')
}

function Quitar-Enlace {
    param([string]$Ruta)
    $ErrorActionPreference = "Continue"   # appcmd escribe avisos en stderr
    $n = Obtener-NombreVDir $Ruta
    & $AppCmd delete vdir "$SiteName/$n" 2>&1 | Out-Null
    # junction de versiones anteriores del script
    if (Test-Path $Ruta) {
        $it = Get-Item $Ruta -Force
        if ($it.Attributes -band [IO.FileAttributes]::ReparsePoint) { cmd /c "rmdir `"$Ruta`"" | Out-Null }
    }
}

function Nuevo-Enlace {
    param([string]$Ruta, [string]$Destino)
    $ErrorActionPreference = "Continue"   # appcmd escribe avisos en stderr
    $n = Obtener-NombreVDir $Ruta
    Quitar-Enlace $Ruta
    & $AppCmd add vdir /app.name:"$SiteName/" /path:"/$n" /physicalPath:"$Destino" | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "No se pudo crear el directorio virtual /$n" }
}

# ---------------- 1. Instalacion y configuracion ----------------
function Instalar-FTP {
    Write-Host ""
    Write-Host "=== INSTALACION Y CONFIGURACION DEL SERVIDOR FTP ===" -ForegroundColor Yellow

    # 1/6 Caracteristicas de Windows
    Escribir-Mensaje "INFO" "[1/6] Verificando IIS y FTP Service..."
    $faltan = @()
    foreach ($f in "Web-Server", "Web-FTP-Server", "Web-FTP-Service", "Web-Scripting-Tools") {
        if (-not (Get-WindowsFeature -Name $f).Installed) { $faltan += $f }
    }
    if ($faltan.Count -gt 0) {
        Escribir-Mensaje "INFO" "Instalando: $($faltan -join ', ')"
        Install-WindowsFeature -Name $faltan -IncludeManagementTools | Out-Null
        Escribir-Mensaje "OK" "Caracteristicas instaladas."
    } else {
        Escribir-Mensaje "OK" "IIS y FTP Service ya estaban instalados."
    }
    Cargar-ModuloIIS

    # 2/6 Grupos y estructura de carpetas
    Escribir-Mensaje "INFO" "[2/6] Creando grupos y estructura de directorios..."
    foreach ($g in $Grupos) {
        if (-not (Get-LocalGroup -Name $g -ErrorAction SilentlyContinue)) {
            New-LocalGroup -Name $g -Description "Grupo FTP $g" | Out-Null
            Escribir-Mensaje "OK" "Grupo '$g' creado."
        } else {
            Escribir-Mensaje "INFO" "Grupo '$g' ya existe."
        }
    }
    $dirs = @($FTPRoot, $DataDir, $GeneralDir, $HomeBase, $PublicDir)
    foreach ($g in $Grupos) { $dirs += (Join-Path $DataDir $g) }
    foreach ($d in $dirs) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
    $leeme = Join-Path $GeneralDir "leeme.txt"
    if (-not (Test-Path $leeme)) {
        Set-Content -Path $leeme -Value "Bienvenido a la carpeta publica - Solo lectura para anonimos"
    }

    # 3/6 Permisos NTFS
    Escribir-Mensaje "INFO" "[3/6] Configurando permisos NTFS..."
    Quitar-Herencia $FTPRoot
    Dar-Permiso $FTPRoot @("*S-1-5-32-544:(OI)(CI)F", "*S-1-5-18:(OI)(CI)F")
    # /general: anonimo (IUSR) solo lectura; los dos grupos pueden escribir
    Dar-Permiso $GeneralDir @("*S-1-5-17:(OI)(CI)RX", "reprobados:(OI)(CI)M", "recursadores:(OI)(CI)M")
    # carpetas de grupo: solo escribe el grupo correspondiente
    foreach ($g in $Grupos) {
        Dar-Permiso (Join-Path $DataDir $g) @("${g}:(OI)(CI)M")
    }
    # raiz del anonimo: solo puede listar
    Dar-Permiso $PublicDir @("*S-1-5-17:(RX)")
    Escribir-Mensaje "OK" "Permisos NTFS aplicados."

    # 4/6 Sitio FTP
    Escribir-Mensaje "INFO" "[4/6] Creando el sitio FTP '$SiteName'..."
    if (-not (Get-Website -Name $SiteName -ErrorAction SilentlyContinue)) {
        New-WebFtpSite -Name $SiteName -Port 21 -PhysicalPath $FTPRoot -Force | Out-Null
    } else {
        Escribir-Mensaje "INFO" "El sitio ya existia; se reaplica la configuracion."
    }
    $p = "IIS:\Sites\$SiteName"
    Set-ItemProperty $p -Name ftpServer.security.authentication.anonymousAuthentication.enabled -Value $true
    Set-ItemProperty $p -Name ftpServer.security.authentication.basicAuthentication.enabled -Value $true
    Set-ItemProperty $p -Name ftpServer.security.ssl.controlChannelPolicy -Value "SslAllow"
    Set-ItemProperty $p -Name ftpServer.security.ssl.dataChannelPolicy -Value "SslAllow"
    Set-ItemProperty $p -Name ftpServer.userIsolation.mode -Value "IsolateAllDirectories"
    # mostrar los directorios virtuales (general, grupo) en el listado al hacer login
    & $AppCmd set site $SiteName /ftpServer.directoryBrowse.showFlags:DisplayVirtualDirectories | Out-Null
    Escribir-Mensaje "OK" "Sitio creado con autenticacion anonima + basica y aislamiento por usuario."
    Nuevo-Enlace (Join-Path $PublicDir "general") $GeneralDir
    Escribir-Mensaje "OK" "Directorio virtual /general para el acceso anonimo."

    # 5/6 Reglas de autorizacion FTP
    Escribir-Mensaje "INFO" "[5/6] Configurando reglas de autorizacion FTP..."
    Clear-WebConfiguration -Filter "/system.ftpServer/security/authorization" -PSPath "IIS:\" -Location $SiteName
    # anonimo: solo lectura
    Add-WebConfiguration -Filter "/system.ftpServer/security/authorization" -PSPath "IIS:\" -Location $SiteName `
        -Value @{ accessType = "Allow"; users = "?"; permissions = 1 }
    # usuarios de los grupos: lectura y escritura (NTFS decide en que carpetas)
    Add-WebConfiguration -Filter "/system.ftpServer/security/authorization" -PSPath "IIS:\" -Location $SiteName `
        -Value @{ accessType = "Allow"; roles = ($Grupos -join ","); permissions = 3 }
    Escribir-Mensaje "OK" "Reglas: anonimo = Read, grupos = Read+Write."

    # 6/6 Firewall y puertos pasivos
    Escribir-Mensaje "INFO" "[6/6] Configurando firewall y puertos pasivos ($PasvMin-$PasvMax)..."
    $appcmd = Join-Path $env:windir "system32\inetsrv\appcmd.exe"
    & $appcmd set config /section:system.ftpServer/firewallSupport /lowDataChannelPort:$PasvMin /highDataChannelPort:$PasvMax /commit:apphost | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "appcmd no pudo configurar el rango de puertos pasivos" }
    Get-NetFirewallRule -DisplayName "FTP Practica5*" -ErrorAction SilentlyContinue | Remove-NetFirewallRule
    New-NetFirewallRule -DisplayName "FTP Practica5 - Control 21" -Direction Inbound -Protocol TCP -LocalPort 21 -Action Allow | Out-Null
    New-NetFirewallRule -DisplayName "FTP Practica5 - Pasivo $PasvMin-$PasvMax" -Direction Inbound -Protocol TCP -LocalPort "$PasvMin-$PasvMax" -Action Allow | Out-Null
    Restart-Service ftpsvc -Force
    try {
        if ((Get-Website -Name $SiteName).State -ne "Started") { Start-Website -Name $SiteName }
    } catch {
        Escribir-Mensaje "WARN" "El sitio ya estaba iniciado o IIS lo inicio solo."
    }
    Escribir-Mensaje "OK" "Servidor FTP listo en el puerto 21."
}

# ---------------- 2. Usuarios ----------------
function Pedir-Grupo {
    param([string]$Texto = "Grupo (reprobados/recursadores)")
    $g = (Read-Host $Texto).Trim().ToLower()
    while ($Grupos -notcontains $g) {
        Escribir-Mensaje "WARN" "Grupo invalido, use 'reprobados' o 'recursadores'."
        $g = (Read-Host $Texto).Trim().ToLower()
    }
    return $g
}

function Crear-UsuarioFTP {
    param([string]$Nombre, [SecureString]$Pass, [string]$Grupo)

    if ($Nombre -notmatch '^[a-zA-Z][a-zA-Z0-9_]{2,19}$') {
        Escribir-Mensaje "ERROR" "Nombre invalido (3-20 caracteres, letras/numeros/_, empieza con letra)."
        return
    }
    if (($Grupos + @("general", "Public", "data")) -contains $Nombre.ToLower()) {
        Escribir-Mensaje "ERROR" "El nombre '$Nombre' esta reservado."
        return
    }

    Escribir-Mensaje "INFO" "Creando usuario: $Nombre (grupo: $Grupo)"

    # usuario local (idempotente)
    if (Get-LocalUser -Name $Nombre -ErrorAction SilentlyContinue) {
        Escribir-Mensaje "WARN" "El usuario '$Nombre' ya existe; se actualizan su grupo y sus carpetas."
    } else {
        try {
            New-LocalUser -Name $Nombre -Password $Pass -PasswordNeverExpires -UserMayNotChangePassword `
                -Description "Usuario FTP" | Out-Null
        } catch {
            Escribir-Mensaje "ERROR" "No se pudo crear el usuario: $($_.Exception.Message)"
            Escribir-Mensaje "WARN" "La contrasena debe cumplir la complejidad de Windows (8+ caracteres, mayuscula, minuscula, numero y simbolo)."
            return
        }
    }

    # grupo (un usuario pertenece a un solo grupo FTP)
    foreach ($g in $Grupos) {
        $esMiembro = Get-LocalGroupMember -Group $g -ErrorAction SilentlyContinue | Where-Object { $_.Name -like "*\$Nombre" }
        if ($esMiembro -and $g -ne $Grupo) { Remove-LocalGroupMember -Group $g -Member $Nombre }
    }
    $yaEsta = Get-LocalGroupMember -Group $Grupo -ErrorAction SilentlyContinue | Where-Object { $_.Name -like "*\$Nombre" }
    if (-not $yaEsta) { Add-LocalGroupMember -Group $Grupo -Member $Nombre }

    # carpeta raiz del usuario y carpeta personal
    $home_ = Join-Path $HomeBase $Nombre
    $personal = Join-Path $home_ $Nombre
    New-Item -ItemType Directory -Path $personal -Force | Out-Null
    Quitar-Herencia $home_
    Dar-Permiso $home_ @("*S-1-5-32-544:(OI)(CI)F", "*S-1-5-18:(OI)(CI)F", "${Nombre}:(RX)")
    Dar-Permiso $personal @("${Nombre}:(OI)(CI)M")

    # lo que ve al hacer login: /general, /<grupo>, /<usuario>
    Nuevo-Enlace (Join-Path $home_ "general") $GeneralDir
    foreach ($g in $Grupos) { Quitar-Enlace (Join-Path $home_ $g) }
    Nuevo-Enlace (Join-Path $home_ $Grupo) (Join-Path $DataDir $Grupo)

    Escribir-Mensaje "OK" "Usuario '$Nombre' listo. Vera: general, $Grupo, $Nombre"
}

function Crear-UsuariosMasivo {
    if (-not (Get-Website -Name $SiteName -ErrorAction SilentlyContinue)) {
        Escribir-Mensaje "ERROR" "Primero ejecute la opcion 1 (instalar y configurar el servidor)."
        return
    }
    $n = 0
    while (-not ([int]::TryParse((Read-Host "Cuantos usuarios desea crear"), [ref]$n)) -or $n -lt 1) {
        Escribir-Mensaje "WARN" "Escriba un numero entero mayor que 0."
    }
    for ($i = 1; $i -le $n; $i++) {
        Write-Host ""
        Write-Host "=== Usuario $i de $n ===" -ForegroundColor Yellow
        $nombre = (Read-Host "Nombre de usuario").Trim()
        $pass   = Read-Host "Contrasena" -AsSecureString
        $grupo  = Pedir-Grupo
        Crear-UsuarioFTP -Nombre $nombre -Pass $pass -Grupo $grupo
    }
}

# ---------------- 3. Cambio de grupo ----------------
function Cambiar-Grupo {
    $u = (Read-Host "Usuario a modificar").Trim()
    $home_ = Join-Path $HomeBase $u
    if (-not (Get-LocalUser -Name $u -ErrorAction SilentlyContinue) -or -not (Test-Path $home_)) {
        Escribir-Mensaje "ERROR" "'$u' no es un usuario FTP creado por este script."
        return
    }
    $actual = @()
    foreach ($g in $Grupos) {
        $m = Get-LocalGroupMember -Group $g -ErrorAction SilentlyContinue | Where-Object { $_.Name -like "*\$u" }
        if ($m) { $actual += $g }
    }
    Escribir-Mensaje "INFO" "Grupo actual de ${u}: $($actual -join ', ')"
    $nuevo = Pedir-Grupo "Nuevo grupo (reprobados/recursadores)"
    if ($actual -contains $nuevo -and $actual.Count -eq 1) {
        Escribir-Mensaje "WARN" "El usuario ya pertenece a '$nuevo'."
        return
    }
    foreach ($g in $actual) {
        Remove-LocalGroupMember -Group $g -Member $u
    }
    Add-LocalGroupMember -Group $nuevo -Member $u
    foreach ($g in $Grupos) { Quitar-Enlace (Join-Path $home_ $g) }
    Nuevo-Enlace (Join-Path $home_ $nuevo) (Join-Path $DataDir $nuevo)
    # IIS guarda en cache el token de inicio de sesion; se reinicia el servicio para aplicar el grupo nuevo
    Restart-Service ftpsvc -Force
    Escribir-Mensaje "OK" "Usuario '$u' movido a '$nuevo'. Debe reconectarse al FTP para ver el cambio."
}

# ---------------- 4. Verificacion ----------------
function Verificar-FTP {
    Write-Host ""
    Write-Host "=== ESTADO DEL SERVIDOR FTP ===" -ForegroundColor Yellow
    $svc = Get-Service ftpsvc -ErrorAction SilentlyContinue
    if ($svc) { Escribir-Mensaje "INFO" "Servicio ftpsvc: $($svc.Status)" } else { Escribir-Mensaje "ERROR" "Servicio ftpsvc no encontrado." }
    if (Get-Module -ListAvailable WebAdministration) {
        Cargar-ModuloIIS
        $s = Get-Website -Name $SiteName -ErrorAction SilentlyContinue
        if ($s) { Escribir-Mensaje "INFO" "Sitio '$SiteName': $($s.State) -> $($s.physicalPath)" }
        else    { Escribir-Mensaje "WARN" "El sitio '$SiteName' no existe todavia." }
    }
    $escucha = Get-NetTCPConnection -LocalPort 21 -State Listen -ErrorAction SilentlyContinue
    if ($escucha) { Escribir-Mensaje "OK" "Puerto 21 en escucha." } else { Escribir-Mensaje "WARN" "Puerto 21 sin escuchar." }
    Write-Host ""
    foreach ($g in $Grupos) {
        $m = Get-LocalGroupMember -Group $g -ErrorAction SilentlyContinue | ForEach-Object { $_.Name -replace '^.*\\', '' }
        Write-Host ("  {0,-13}: {1}" -f $g, ($m -join ", "))
    }
    Write-Host ""
    Write-Host "  Directorios virtuales del sitio:"
    & $AppCmd list vdir /app.name:"$SiteName/" | ForEach-Object {
        if ($_ -match 'VDIR "[^/]+/(?<v>[^"]+)" \(physicalPath:(?<p>[^)]*)\)') {
            Write-Host ("    /{0,-28} -> {1}" -f $Matches.v, $Matches.p)
        }
    }
}

# ---------------- Menu principal ----------------
function Mostrar-Menu {
    Write-Host ""
    Write-Host "==========================================" -ForegroundColor Cyan
    Write-Host "     SERVIDOR FTP - WINDOWS SERVER (IIS) v5" -ForegroundColor Cyan
    Write-Host "==========================================" -ForegroundColor Cyan
    Write-Host "  1) Instalar y configurar el servidor FTP"
    Write-Host "  2) Crear usuarios (creacion masiva)"
    Write-Host "  3) Cambiar un usuario de grupo"
    Write-Host "  4) Verificar estado y usuarios"
    Write-Host "  0) Salir"
}

$esAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $esAdmin) { Escribir-Mensaje "ERROR" "Ejecute este script como Administrador."; exit 1 }

do {
    Mostrar-Menu
    $op = Read-Host "Seleccione una opcion"
    try {
        switch ($op) {
            "1" { Instalar-FTP }
            "2" { Crear-UsuariosMasivo }
            "3" { Cambiar-Grupo }
            "4" { Verificar-FTP }
            "0" { Escribir-Mensaje "INFO" "Saliendo..." }
            default { Escribir-Mensaje "WARN" "Opcion invalida." }
        }
    } catch {
        Escribir-Mensaje "ERROR" $_.Exception.Message
    }
    if ($op -ne "0") { Read-Host "Presione Enter para continuar" | Out-Null }
} while ($op -ne "0")
