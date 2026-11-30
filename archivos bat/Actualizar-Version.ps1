# Compila el ejecutable manteniendo una sola versión en todo el proyecto.
# Uso: .\Actualizar-Version.ps1 -Version 9.9
#      .\Actualizar-Version.ps1   -> recompila con la versión actual del script
param(
    [string]$Version = ''
)

$ErrorActionPreference = 'Stop'
$directorio = Split-Path -Parent $MyInvocation.MyCommand.Path
$raiz      = Split-Path -Parent $directorio
$origen    = Join-Path $directorio 'Organizador.ps1'
$copia     = Join-Path $raiz 'Organizador.ps1'
$salida    = Join-Path $directorio 'GestorDocumentalPro.exe'
$icono     = Join-Path $directorio 'JPS.ico'
$temp      = Join-Path $env:TEMP 'opencode'

$patronVersion = '(?m)^' + [regex]::Escape('$script:VersionApp') + '\s*=\s*''[^'']+'''

if (-not $Version) {
    $texto = Get-Content -LiteralPath $origen -Raw -Encoding UTF8
    $coincidencia = [regex]::Match($texto, $patronVersion)
    if (-not $coincidencia.Success) { throw 'No se encontró $script:VersionApp en el script fuente.' }
    $Version = $coincidencia.Groups[1].Value.Replace("'", '')
}
if ($Version -notmatch '^\d+\.\d+$') { throw 'Formato de versión incorrecto. Usa por ejemplo: 9.9' }

# La fuente en "archivos bat" es la única autoridad: se copia completa a la raíz.
Copy-Item -LiteralPath $origen -Destination $copia -Force

foreach ($archivo in @($origen, $copia)) {
    $texto = Get-Content -LiteralPath $archivo -Raw -Encoding UTF8
    if (-not [regex]::IsMatch($texto, $patronVersion)) { throw "No se encontró la versión en: $archivo" }
    $texto = [regex]::Replace($texto, $patronVersion, "`$script:VersionApp = '$Version'")
    [System.IO.File]::WriteAllText($archivo, $texto, (New-Object System.Text.UTF8Encoding($true)))
}

foreach ($archivo in @($origen, $copia)) {
    $tokens = $null; $errores = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path -LiteralPath $archivo), [ref]$tokens, [ref]$errores)
    if ($errores.Count -gt 0) { throw "$archivo tiene $($errores.Count) error(es) de sintaxis." }
}

$dlls = @{
    '%TEMP%\GDP_PDF_Tools\BouncyCastle.Crypto.dll' = Join-Path $temp 'BouncyCastle.Crypto.dll'
    '%TEMP%\GDP_PDF_Tools\itextsharp.dll'          = Join-Path $temp 'itextsharp.dll'
}
foreach ($dll in $dlls.Values) { if (-not (Test-Path -LiteralPath $dll)) { throw "Falta la DLL: $dll" } }

$abiertos = Get-Process -Name 'GestorDocumentalPro' -ErrorAction SilentlyContinue
if ($abiertos) {
    $abiertos | ForEach-Object { Stop-Process -Id $_.Id -Force }
    Start-Sleep -Seconds 2
}

$respaldo = Join-Path $temp ('GestorDocumentalPro.exe.pre' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.bak')
if (Test-Path -LiteralPath $salida) { Copy-Item -LiteralPath $salida -Destination $respaldo -Force }

Import-Module ps2exe -Force
Invoke-ps2exe -inputFile $origen -outputFile $salida -iconFile $icono -noConsole -STA -embedFiles $dlls `
    -title 'Gestor Documental Pro' -product 'Gestor Documental Pro' `
    -description 'Gestor documental compacto con 3 temas y ayuda emergente en cada boton' `
    -version "$Version.0.0" -copyright 'Juan Pablo Sepulveda Saavedra' -company 'JPS'

$info = Get-Item -LiteralPath $salida
"Version app: $Version | Version exe: $($info.VersionInfo.ProductVersion) | Tamano: $($info.Length) bytes | Fecha: $($info.LastWriteTime)"
"Respaldo: $respaldo"
