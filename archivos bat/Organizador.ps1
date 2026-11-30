      Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[void][System.Reflection.Assembly]::LoadWithPartialName('Microsoft.VisualBasic')

# Versión visible de la app. Se incrementa con cada cambio (NO confundir con GDP94, marca de licencia).
$script:VersionApp = '9.17'

# ==========================================
# SISTEMA DE LICENCIAS ENDURECIDO
# ==========================================
$global:RutaRegistro = "HKCU:\Software\GestorDocumentalPro"
$global:AvisoLicencia = ""

# Marca de version y secreto HMAC (las claves en claro NO van en el .exe)
$script:MarcaLic = "GDP94"
$script:SecretoHMAC = [System.Text.Encoding]::UTF8.GetBytes("JPS|GDP|2026|#kQ9zLmW")

# Tabla de claves validas: solo el HASH SHA256 de cada clave
$script:TablaClaves = @{
    "42bd2180b6d2ea239df9c13f9c1c87214d8d856b816bc70a314a7017beb4ccff" = @{ Tipo = "Prueba (1 Mes)";  Meses = 1;  EsPrueba = $true;  Permanente = $false }
    "52501d47c4c22562b700205c3764f367c00f4954001da64307a144e590c2e9c6" = @{ Tipo = "Basica (3 Meses)"; Meses = 3;  EsPrueba = $false; Permanente = $false }
    "4d4de441026167c6aec21d93378a5b764274d10ef9989be9e31a481fb1f3359c" = @{ Tipo = "VIP (12 Meses)";   Meses = 12; EsPrueba = $false; Permanente = $false }
    "95d1280b8b088179caba7a5dbe74c12945821bea834e37266eb0a4d4f22abe70" = @{ Tipo = "PERMANENTE";       Meses = 0;  EsPrueba = $false; Permanente = $true }
}

function Get-HashTexto([string]$texto) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($script:MarcaLic + "|" + $texto)
        return (($sha.ComputeHash($bytes) | ForEach-Object { $_.ToString("x2") }) -join "")
    } finally { $sha.Dispose() }
}

function Get-IdMaquina {
    $guid = (Get-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\Cryptography" -Name "MachineGuid" -ErrorAction SilentlyContinue).MachineGuid
    if (-not $guid) { $guid = [System.Environment]::MachineName }
    return (Get-HashTexto $guid)
}

function Firmar-Payload([string]$payload) {
    $hmac = New-Object System.Security.Cryptography.HMACSHA256
    try {
        $hmac.Key = $script:SecretoHMAC
        return [Convert]::ToBase64String($hmac.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($payload)))
    } finally { $hmac.Dispose() }
}

function Leer-PayloadGuardado {
    # Devuelve los datos de licencia o $null si fueron manipulados
    if (-not (Test-Path -LiteralPath $global:RutaRegistro)) { return $null }
    $regDatos = Get-ItemProperty -Path $global:RutaRegistro -Name "Datos" -ErrorAction SilentlyContinue
    $regFirma = Get-ItemProperty -Path $global:RutaRegistro -Name "Firma" -ErrorAction SilentlyContinue
    if ($null -eq $regDatos -or $null -eq $regDatos.Datos) { return $null }
    if ($null -eq $regFirma -or $null -eq $regFirma.Firma) { return $null }
    # Verificar firma HMAC: cualquier edicion manual la invalida
    if ((Firmar-Payload $regDatos.Datos) -ne $regFirma.Firma) { return $null }
    $partes = $regDatos.Datos.Split("|")
    if ($partes.Count -ne 5 -or $partes[0] -ne "v1") { return $null }
    # Verificar amarre a esta maquina: copiar el registro a otro PC no funciona
    if ($partes[3] -ne (Get-IdMaquina)) { return $null }
    return @{ Tipo = $partes[1]; VencimientoTexto = $partes[2]; PruebaUsada = ($partes[4] -eq "SI") }
}

function Nueva-LicenciaInvalida {
    return (New-Object PSObject -Property @{ Estado = "No Activado"; Vencimiento = [datetime]"2000-01-01"; Permanente = $false })
}

function Leer-Licencia {
    $global:AvisoLicencia = ""

    $datos = Leer-PayloadGuardado

    if ($null -eq $datos) {
        if (Test-Path -LiteralPath $global:RutaRegistro) {
            $regDatos = Get-ItemProperty -Path $global:RutaRegistro -Name "Datos" -ErrorAction SilentlyContinue
            if ($null -ne $regDatos -and $null -ne $regDatos.Datos) {
                $global:AvisoLicencia = "Se detecto que la informacion de la licencia fue modificada o copiada ilegitimamente.`nLa licencia actual no es valida."
            }
        }
        return (Nueva-LicenciaInvalida)
    }

    # --- Anti-rollback: la fecha del sistema no puede retroceder ---
    $hoy = Get-Date
    $regSello = Get-ItemProperty -Path $global:RutaRegistro -Name "SelloFecha" -ErrorAction SilentlyContinue
    if ($null -eq $regSello -or $null -eq $regSello.SelloFecha) {
        $global:AvisoLicencia = "La proteccion de la licencia fue alterada (sello de fecha ausente).`nLa licencia actual no es valida."
        return (Nueva-LicenciaInvalida)
    }
    $sello = $hoy
    try { $sello = [datetime]::ParseExact($regSello.SelloFecha, "yyyy-MM-dd", [System.Globalization.CultureInfo]::InvariantCulture) } catch {
        $global:AvisoLicencia = "La proteccion de la licencia fue alterada (sello de fecha invalido).`nLa licencia actual no es valida."
        return (Nueva-LicenciaInvalida)
    }
    if ($hoy.Date -lt $sello.Date.AddDays(-3)) {
        $global:AvisoLicencia = "Se detecto un retroceso en la fecha del sistema.`nPor seguridad, la licencia fue bloqueada. Corrige la fecha y vuelve a activar."
        return (Nueva-LicenciaInvalida)
    }
    if ($hoy.Date -gt $sello.Date) {
        New-ItemProperty -Path $global:RutaRegistro -Name "SelloFecha" -Value $hoy.ToString("yyyy-MM-dd") -PropertyType String -Force | Out-Null
    }

    $estado = $datos.Tipo
    $vencimiento = [datetime]"2000-01-01"
    $esPermanente = $false

    if ($datos.VencimientoTexto -eq "PERMANENTE") {
        $esPermanente = $true
        $estado = "Permanente"
    } else {
        try { $vencimiento = [datetime]::ParseExact($datos.VencimientoTexto, "yyyy-MM-dd", [System.Globalization.CultureInfo]::InvariantCulture) } catch { }
    }

    return (New-Object PSObject -Property @{ Estado = $estado; Vencimiento = $vencimiento; Permanente = $esPermanente })
}

function Procesar-Clave ($intentoClave) {
    $hashIngresado = Get-HashTexto $intentoClave.Trim()
    if (-not $script:TablaClaves.ContainsKey($hashIngresado)) { return $false }

    $plan = $script:TablaClaves[$hashIngresado]
    $fechaActual = Get-Date

    # Leer estado previo (para prueba usada y para no perder dias al renovar)
    $pruebaUsada = $false
    $vencimientoActual = [datetime]"2000-01-01"
    $datosPrevios = Leer-PayloadGuardado
    if ($null -ne $datosPrevios) {
        $pruebaUsada = $datosPrevios.PruebaUsada
        if ($datosPrevios.VencimientoTexto -ne "PERMANENTE") {
            try { $vencimientoActual = [datetime]::ParseExact($datosPrevios.VencimientoTexto, "yyyy-MM-dd", [System.Globalization.CultureInfo]::InvariantCulture) } catch { }
        }
    }

    if ($plan.EsPrueba -and $pruebaUsada) {
        [void][System.Windows.Forms.MessageBox]::Show("La clave de prueba ya fue utilizada en este equipo. Debes utilizar una clave de renovacion o permanente.", "Prueba Agotada", 0, [System.Windows.Forms.MessageBoxIcon]::Warning)
        return $false
    }

    if ($plan.Permanente) {
        $valorVencimiento = "PERMANENTE"
        $mensajeExito = "¡Activacion completa! La aplicacion ha sido desbloqueada de forma PERMANENTE."
    } else {
        # Renovacion desde el vencimiento actual si aun es vigente (no pierde dias)
        $base = $fechaActual
        if ($vencimientoActual -gt $base) { $base = $vencimientoActual }
        $nuevaFecha = $base.AddMonths($plan.Meses)
        $valorVencimiento = $nuevaFecha.ToString("yyyy-MM-dd")
        $mensajeExito = "¡Clave aceptada! Licencia $($plan.Tipo) activa hasta el $($nuevaFecha.ToString('dd-MM-yyyy'))."
    }

    $pruebaFlag = "NO"
    if ($pruebaUsada -or $plan.EsPrueba) { $pruebaFlag = "SI" }

    $payload = "v1|$($plan.Tipo)|$valorVencimiento|$(Get-IdMaquina)|$pruebaFlag"
    $firma = Firmar-Payload $payload

    if (-not (Test-Path -LiteralPath $global:RutaRegistro)) { New-Item -Path $global:RutaRegistro -Force | Out-Null }
    New-ItemProperty -Path $global:RutaRegistro -Name "Datos" -Value $payload -PropertyType String -Force | Out-Null
    New-ItemProperty -Path $global:RutaRegistro -Name "Firma" -Value $firma -PropertyType String -Force | Out-Null
    New-ItemProperty -Path $global:RutaRegistro -Name "SelloFecha" -Value (Get-Date).ToString("yyyy-MM-dd") -PropertyType String -Force | Out-Null

    # Limpiar valores en texto plano de versiones anteriores
    Remove-ItemProperty -Path $global:RutaRegistro -Name "Vencimiento" -ErrorAction SilentlyContinue
    Remove-ItemProperty -Path $global:RutaRegistro -Name "Tipo" -ErrorAction SilentlyContinue
    Remove-ItemProperty -Path $global:RutaRegistro -Name "PruebaUtilizada" -ErrorAction SilentlyContinue

    [void][System.Windows.Forms.MessageBox]::Show($mensajeExito, "Activacion Exitosa", 0, [System.Windows.Forms.MessageBoxIcon]::Information)
    return $true
}

# --- CONTROL DE ARRANQUE SEGURO ---
$infoLicencia = Leer-Licencia
if ($global:AvisoLicencia -ne "") {
    [void][System.Windows.Forms.MessageBox]::Show($global:AvisoLicencia, "Licencia Alterada", 0, [System.Windows.Forms.MessageBoxIcon]::Warning)
}
$fechaActual = Get-Date
$estaVencido = ($fechaActual -gt $infoLicencia.Vencimiento)
$arrancarApp = $true

if ($infoLicencia.Permanente -eq $false -and $estaVencido -eq $true) {
    $textoCaja = "El periodo de uso ha expirado o el software no esta activado.`n`nIngresa una clave de producto valida:"
    $intentoClave = [Microsoft.VisualBasic.Interaction]::InputBox($textoCaja, "Activacion Requerida", "")
    
    if ($intentoClave) {
        $exito = Procesar-Clave $intentoClave
        if ($exito -eq $false) {
            [void][System.Windows.Forms.MessageBox]::Show("Clave incorrecta. Ejecuta nuevamente la aplicacion.", "Acceso Denegado", 0, [System.Windows.Forms.MessageBoxIcon]::Error)
            $arrancarApp = $false
        } else {
            $infoLicencia = Leer-Licencia 
        }
    } else {
        $arrancarApp = $false
    }
}

# ==========================================
# CONSTRUCCIÓN DE LA APLICACIÓN
# ==========================================
if ($arrancarApp -eq $true) {

    $form = New-Object System.Windows.Forms.Form
    $form.Size = New-Object System.Drawing.Size(360, 760)
    $form.StartPosition = "CenterScreen"
    $form.FormBorderStyle = "FixedDialog"
    $form.MaximizeBox = $false
    $form.BackColor = [System.Drawing.Color]::FromArgb(245, 245, 245)

    function Actualizar-TituloVentana {
        $info = Leer-Licencia
        if ($info.Permanente) {
            $form.Text = "Gestor Documental Pro v$script:VersionApp | Licencia: PERMANENTE"
        } else {
            $fechaTxt = $info.Vencimiento.ToString("dd-MM-yyyy")
            $est = $info.Estado
            $form.Text = "Gestor Documental Pro v$script:VersionApp | Licencia: $est (Vence: $fechaTxt)"
        }
    }
    Actualizar-TituloVentana

    $global:HistorialAcciones = New-Object System.Collections.Generic.List[PSObject]
    $global:RutaTrabajo = $PWD.ProviderPath

    $fontBtn = New-Object System.Drawing.Font("Segoe UI", 9, [System.Drawing.FontStyle]::Bold)
    $fontTitle = New-Object System.Drawing.Font("Segoe UI", 10, [System.Drawing.FontStyle]::Bold)
    $fontText = New-Object System.Drawing.Font("Segoe UI", 9, [System.Drawing.FontStyle]::Regular)
    $fontMail = New-Object System.Drawing.Font("Consolas", 9, [System.Drawing.FontStyle]::Regular)

    # ==========================================================
    # INICIO HELPERS TOPOS (migrados de procesar_topos.py)
    # ==========================================================
    $script:ArchivosExcluidosTopos = @(
        "procesar_topos.py",
        "unir_dos_pdfs.py",
        "automatizar_protocolo.py",
        "ejecutar_flujo.py"
    )
    $script:LibreriasPDFCargadas = $false
    $script:ToposStats = $null
    $script:OnProgresoTopos = $null
    $script:RutaLogVigilancia = Join-Path $env:TEMP 'GDP_Vigilancia.log'

    function Escribir-LogVigilancia {
        param([string]$Texto)
        try {
            $linea = '{0} {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Texto
            if (Test-Path -LiteralPath $script:RutaLogVigilancia) {
                $info = Get-Item -LiteralPath $script:RutaLogVigilancia
                if ($info.Length -gt 1048576) {
                    $destino = $script:RutaLogVigilancia + '.old'
                    if (Test-Path -LiteralPath $destino) { Remove-Item -LiteralPath $destino -Force }
                    Move-Item -LiteralPath $script:RutaLogVigilancia -Destination $destino -Force
                }
            }
            Add-Content -LiteralPath $script:RutaLogVigilancia -Value $linea -Encoding UTF8
        } catch {}
    }

    function Inicializar-EstadisticasTopos {
        $script:ToposStats = @{
            Subcarpetas = 0
            Pdf         = 0
            Zip         = 0
            Omitidas    = 0
            Errores     = 0
            Mensajes    = New-Object System.Collections.Generic.List[string]
        }
    }

    function Add-MensajeTopos {
        param([string]$Texto)
        if ($null -ne $script:ToposStats -and $null -ne $script:ToposStats.Mensajes) {
            [void]$script:ToposStats.Mensajes.Add($Texto)
        }
        if ($Texto.StartsWith('[VIGILANCIA]')) { Escribir-LogVigilancia $Texto }
    }

    function Test-EsArchivoIgnoradoTopos {
        param([System.IO.FileInfo]$Archivo)

        if ($null -eq $Archivo) { return $true }
        if ($script:ArchivosExcluidosTopos -contains $Archivo.Name) { return $true }
        if ($Archivo.Name.StartsWith("~`$")) { return $true }
        if ($Archivo.Name.StartsWith("__TMP_")) { return $true }
        return $false
    }

    function Esperar-ArbolLibreTopos {
        param([System.IO.FileInfo]$Archivo, [double]$Timeout = 15)

        $inicio = Get-Date
        $ultimoTam = [long]-1
        while (((Get-Date) - $inicio).TotalSeconds -lt $Timeout) {
            $Archivo.Refresh()
            if (-not $Archivo.Exists) {
                Start-Sleep -Milliseconds 300
                continue
            }
            try {
                $tam = $Archivo.Length
                $stream = [System.IO.File]::Open($Archivo.FullName, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
                $stream.Dispose()
                if ($tam -gt 0 -and $tam -eq $ultimoTam) { return $true }
                $ultimoTam = $tam
            } catch {
                # El archivo todavia esta bloqueado; se reintenta.
            }
            Start-Sleep -Milliseconds 400
        }
        $Archivo.Refresh()
        return $Archivo.Exists
    }

    function Asegurar-LibreriasPDF {
        param($Etiqueta = $null, $Barra = $null)

        function Set-EstadoPDF {
            param([string]$Texto, [int]$Valor)
            if ($null -ne $Etiqueta) { try { $Etiqueta.Text = $Texto } catch {} }
            if ($null -ne $Barra) { try { $Barra.Value = $Valor } catch {} }
            try { [System.Windows.Forms.Application]::DoEvents() } catch {}
        }

        if ($script:LibreriasPDFCargadas) { return $true }

        $toolsDir = Join-Path $env:TEMP "GDP_PDF_Tools"
        if (-not (Test-Path -LiteralPath $toolsDir)) { New-Item -ItemType Directory -Path $toolsDir -Force | Out-Null }

        $bcDll = Join-Path $toolsDir "BouncyCastle.Crypto.dll"
        $itDll = Join-Path $toolsDir "itextsharp.dll"

        if (-not (Test-Path -LiteralPath $bcDll) -or -not (Test-Path -LiteralPath $itDll)) {
            throw "No se encontraron las librerías PDF en '$toolsDir'. El ejecutable debe incluirlas incrustadas."
        }

        Set-EstadoPDF "Cargando librerías en memoria..." 10
        Unblock-File -Path $bcDll -ErrorAction SilentlyContinue
        Unblock-File -Path $itDll -ErrorAction SilentlyContinue
        [System.Reflection.Assembly]::LoadFrom($bcDll) | Out-Null
        $assemblyIt = [System.Reflection.Assembly]::LoadFrom($itDll)
        if ($null -eq $assemblyIt) { throw "No se pudo cargar iTextSharp en memoria." }
        $script:LibreriasPDFCargadas = $true
        return $true
    }

    function Unir-PdfsTopos {
        param([string[]]$RutasPdf, [string]$RutaSalida)

        if ($null -eq $RutasPdf -or $RutasPdf.Count -eq 0) { throw "No hay PDFs para unir." }
        [void](Asegurar-LibreriasPDF)

        $readers = New-Object System.Collections.Generic.List[object]
        $document = $null
        $fs = $null
        $copy = $null

        try {
            foreach ($ruta in $RutasPdf) {
                $reader = New-Object iTextSharp.text.pdf.PdfReader($ruta)
                [void]$readers.Add($reader)

                if ($null -eq $document) {
                    $document = New-Object iTextSharp.text.Document($reader.GetPageSizeWithRotation(1))
                    $fs = New-Object System.IO.FileStream($RutaSalida, [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write)
                    $copy = New-Object iTextSharp.text.pdf.PdfCopy($document, $fs)
                    $document.Open()
                }

                for ($pag = 1; $pag -le $reader.NumberOfPages; $pag++) {
                    $copy.AddPage($copy.GetImportedPage($reader, $pag))
                }
            }
            $document.Close()
            $fs.Close()
        } finally {
            if ($null -ne $document) { try { $document.Close() } catch {} }
            if ($null -ne $fs) { try { $fs.Dispose() } catch {} }
            foreach ($r in $readers) { try { $r.Close() } catch {} }
        }
    }

    function Extraer-ProtocoloDesdePdfTopos {
        param([string]$RutaPdf)

        [void](Asegurar-LibreriasPDF)
        $reader = $null
        try {
            $reader = New-Object iTextSharp.text.pdf.PdfReader($RutaPdf)
            $sb = New-Object System.Text.StringBuilder
            for ($pag = 1; $pag -le $reader.NumberOfPages; $pag++) {
                [void]$sb.AppendLine([iTextSharp.text.pdf.parser.PdfTextExtractor]::GetTextFromPage($reader, $pag))
            }
            $texto = $sb.ToString()

            foreach ($linea in ($texto -split "`r?`n")) {
                if ($linea.ToUpperInvariant().Contains("PROTOCOLO") -and $linea.ToUpperInvariant() -match '1002-\d{2}-[A-Z0-9-]+') {
                    return $Matches[0].Trim()
                }
            }
            if ($texto.ToUpperInvariant() -match '1002-\d{2}-[A-Z0-9-]+') { return $Matches[0].Trim() }
            throw "No se encontró el N° PROTOCOLO dentro de '$([System.IO.Path]::GetFileName($RutaPdf))'."
        } finally {
            if ($null -ne $reader) { try { $reader.Close() } catch {} }
        }
    }

    function Obtener-NombreBaseFinalTopos {
        param([System.IO.DirectoryInfo]$Carpeta, [System.IO.FileInfo]$PdfReferencia = $null)

        # El nombre de la carpeta manda: se usa tal cual, sin agregar sufijos.
        $nombreCarpeta = $Carpeta.Name.Trim()
        if ($nombreCarpeta -and @("AUTOMATIZAR", "TOPOS") -notcontains $nombreCarpeta.ToUpperInvariant()) {
            return $nombreCarpeta
        }

        # En carpetas genéricas se toma el protocolo del PDF, también sin sufijos.
        if ($null -ne $PdfReferencia -and $PdfReferencia.Exists) {
            return (Extraer-ProtocoloDesdePdfTopos $PdfReferencia.FullName).Trim()
        }

        throw "No se pudo determinar el nombre base para '$($Carpeta.FullName)'."
    }

    function Procesar-SubcarpetaTopos {
        param([System.IO.DirectoryInfo]$Subcarpeta)

        if ($null -eq $Subcarpeta -or -not $Subcarpeta.Exists) { return }

        $archivosIniciales = @(Get-ChildItem -LiteralPath $Subcarpeta.FullName -File -Force | Where-Object { -not (Test-EsArchivoIgnoradoTopos $_) })
        if ($archivosIniciales.Count -eq 0) { return }

        foreach ($archivo in $archivosIniciales) { [void](Esperar-ArbolLibreTopos $archivo) }
        $script:ToposStats.Subcarpetas++

        $pdfReferencia = $archivosIniciales | Where-Object { $_.Extension -ieq ".pdf" } | Sort-Object Name | Select-Object -First 1
        $nombreBase = Obtener-NombreBaseFinalTopos $Subcarpeta $pdfReferencia
        $pdfFinal = Join-Path $Subcarpeta.FullName ($nombreBase + ".pdf")
        $zipFinal = Join-Path $Subcarpeta.FullName ($nombreBase + ".zip")

        $ptPdfs = @($archivosIniciales | Where-Object {
            $_.Name.ToUpperInvariant().StartsWith("PT") -and
            $_.Extension -ieq ".pdf" -and
            $_.FullName -ine $pdfFinal
        } | Sort-Object Name)

        $pdfsYaFusionados = @()

        if ($ptPdfs.Count -gt 0) {
            $principales = @($ptPdfs | Where-Object { $_.Name.Trim() -match '^PT\s*\d+' })
            if ($principales.Count -gt 0) { $pdfPrincipal = $principales[0] } else { $pdfPrincipal = $ptPdfs[0] }

            $otrosPt = @($ptPdfs | Where-Object { $_.FullName -ine $pdfPrincipal.FullName })
            $nombresOtrosPt = @($otrosPt | ForEach-Object { $_.FullName })

            $demasPdfs = @($archivosIniciales | Where-Object {
                $_.Extension -ieq ".pdf" -and
                $_.FullName -ine $pdfPrincipal.FullName -and
                $nombresOtrosPt -notcontains $_.FullName -and
                $_.FullName -ine $pdfFinal
            } | Sort-Object Name)

            $adjuntos = @($otrosPt) + @($demasPdfs)
            $listaParaUnir = @($pdfPrincipal) + @($adjuntos)
            $pdfTmp = Join-Path $Subcarpeta.FullName "__TMP_PROTOCOLO_FUSIONADO__.pdf"

            Unir-PdfsTopos ($listaParaUnir | ForEach-Object { $_.FullName }) $pdfTmp

            if (Test-Path -LiteralPath $pdfFinal) { Remove-Item -LiteralPath $pdfFinal -Force }
            Move-Item -LiteralPath $pdfTmp -Destination $pdfFinal -Force

            $pdfsYaFusionados = @($listaParaUnir | ForEach-Object { $_.FullName })
            $script:ToposStats.Pdf++
            Add-MensajeTopos ("[{0}] PDF generado: {1}" -f $Subcarpeta.Name, (Split-Path $pdfFinal -Leaf))
        } elseif (Test-Path -LiteralPath $pdfFinal) {
            Add-MensajeTopos ("[{0}] PDF ya existente: {1}" -f $Subcarpeta.Name, (Split-Path $pdfFinal -Leaf))
        } else {
            $script:ToposStats.Omitidas++
            Add-MensajeTopos ("[{0}] Sin PDFs 'PT' ni '{1}'. Se omite." -f $Subcarpeta.Name, (Split-Path $pdfFinal -Leaf))
            return
        }

        # Se comprime TODO el contenido de la subcarpeta, incluyendo subcarpetas anidadas.
        $raizZip = $Subcarpeta.FullName.TrimEnd('\')
        $entradasZip = New-Object System.Collections.Generic.List[object]

        foreach ($item in (Get-ChildItem -LiteralPath $raizZip -File -Force)) {
            if (Test-EsArchivoIgnoradoTopos $item) { continue }
            if ($pdfsYaFusionados -contains $item.FullName) { continue }
            if ($item.FullName -ieq $pdfFinal -or $item.FullName -ieq $zipFinal) { continue }
            [void]$entradasZip.Add([pscustomobject]@{ Ruta = $item.FullName; NombreZip = $item.Name; EsDirectorio = $false })
        }

        $directoriosParaZip = @(Get-ChildItem -LiteralPath $raizZip -Directory -Recurse -Force | Sort-Object { $_.FullName.Length })

        foreach ($dir in $directoriosParaZip) {
            $relativo = $dir.FullName.Substring($raizZip.Length + 1).Replace('\', '/')
            [void]$entradasZip.Add([pscustomobject]@{ Ruta = $dir.FullName; NombreZip = ($relativo + '/'); EsDirectorio = $true })
        }

        foreach ($dir in $directoriosParaZip) {
            foreach ($item in (Get-ChildItem -LiteralPath $dir.FullName -File -Force)) {
                if (Test-EsArchivoIgnoradoTopos $item) { continue }
                $relativo = $item.FullName.Substring($raizZip.Length + 1).Replace('\', '/')
                [void]$entradasZip.Add([pscustomobject]@{ Ruta = $item.FullName; NombreZip = $relativo; EsDirectorio = $false })
            }
        }

        if ($entradasZip.Count -gt 0) {
            $zipTmp = Join-Path $Subcarpeta.FullName ("__" + $nombreBase + "__.zip")
            if (Test-Path -LiteralPath $zipTmp) { Remove-Item -LiteralPath $zipTmp -Force }
            Add-Type -AssemblyName System.IO.Compression
            Add-Type -AssemblyName System.IO.Compression.FileSystem

            $zipArchive = [System.IO.Compression.ZipFile]::Open($zipTmp, [System.IO.Compression.ZipArchiveMode]::Create)
            try {
                foreach ($entrada in $entradasZip) {
                    if ($entrada.EsDirectorio) {
                        [void]$zipArchive.CreateEntry($entrada.NombreZip)
                    } else {
                        [void][System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zipArchive, $entrada.Ruta, $entrada.NombreZip, [System.IO.Compression.CompressionLevel]::Optimal)
                    }
                }
            } finally {
                $zipArchive.Dispose()
            }

            if (Test-Path -LiteralPath $zipFinal) { Remove-Item -LiteralPath $zipFinal -Force }
            Move-Item -LiteralPath $zipTmp -Destination $zipFinal -Force
            $script:ToposStats.Zip++
            Add-MensajeTopos ("[{0}] ZIP generado: {1} ({2} entradas)" -f $Subcarpeta.Name, (Split-Path $zipFinal -Leaf), $entradasZip.Count)
        }

        foreach ($item in @($pdfsYaFusionados) + @($entradasZip | Where-Object { -not $_.EsDirectorio } | ForEach-Object { $_.Ruta })) {
            try {
                if (Test-Path -LiteralPath $item) { Remove-Item -LiteralPath $item -Force }
            } catch {
                $script:ToposStats.Errores++
                Add-MensajeTopos ("[{0}] AVISO: no se pudo eliminar '{1}': {2}" -f $Subcarpeta.Name, (Split-Path $item -Leaf), $_.Exception.Message)
            }
        }

        # Se eliminan las carpetas que quedaron vacías después de comprimir.
        foreach ($dir in @($directoriosParaZip | Sort-Object { $_.FullName.Length } -Descending)) {
            try {
                if (Test-Path -LiteralPath $dir.FullName -PathType Container) {
                    if (@(Get-ChildItem -LiteralPath $dir.FullName -Force).Count -eq 0) {
                        Remove-Item -LiteralPath $dir.FullName -Force
                    }
                }
            } catch {
                $script:ToposStats.Errores++
                Add-MensajeTopos ("[{0}] AVISO: no se pudo eliminar carpeta vacía '{1}': {2}" -f $Subcarpeta.Name, $dir.Name, $_.Exception.Message)
            }
        }

        # Si el nombre trae sufijo (_B, _C, ...), se guarda el resultado en Rev_<sufijo>.
        $coincidenciaSufijo = [regex]::Match($Subcarpeta.Name, '_([^_].*)$')
        if ($coincidenciaSufijo.Success) {
            $nombreRev = 'Rev_' + $coincidenciaSufijo.Groups[1].Value
            $rutaRev = Join-Path $Subcarpeta.FullName $nombreRev
            try {
                if (-not (Test-Path -LiteralPath $rutaRev -PathType Container)) {
                    New-Item -Path $rutaRev -ItemType Directory -Force | Out-Null
                }
                foreach ($archivoFinal in @($pdfFinal, $zipFinal)) {
                    if (Test-Path -LiteralPath $archivoFinal) {
                        $destino = Join-Path $rutaRev (Split-Path $archivoFinal -Leaf)
                        if (Test-Path -LiteralPath $destino) { Remove-Item -LiteralPath $destino -Force }
                        Move-Item -LiteralPath $archivoFinal -Destination $destino -Force
                    }
                }
                Add-MensajeTopos ("[{0}] Archivos guardados en: {1}" -f $Subcarpeta.Name, $nombreRev)
            } catch {
                $script:ToposStats.Errores++
                Add-MensajeTopos ("[{0}] AVISO: no se pudo mover a '{1}': {2}" -f $Subcarpeta.Name, $nombreRev, $_.Exception.Message)
            }
        }
    }

    function Procesar-RutaTopos {
        param([string]$RutaObjetivo)

        if (-not (Test-Path -LiteralPath $RutaObjetivo -PathType Container)) {
            throw "La ruta no existe: $RutaObjetivo"
        }
        if ($null -eq $script:ToposStats) { Inicializar-EstadisticasTopos }

        $subcarpetas = @(Get-ChildItem -LiteralPath $RutaObjetivo -Directory -Force | Sort-Object Name)

        if ($subcarpetas.Count -gt 0) {
            for ($i = 0; $i -lt $subcarpetas.Count; $i++) {
                $porcentaje = [int](($i / $subcarpetas.Count) * 100)
                if ($null -ne $script:OnProgresoTopos) {
                    & $script:OnProgresoTopos ("Procesando carpeta $($i + 1) de $($subcarpetas.Count): $($subcarpetas[$i].Name)") $porcentaje
                }
                try {
                    Procesar-SubcarpetaTopos $subcarpetas[$i]
                } catch {
                    $script:ToposStats.Errores++
                    Add-MensajeTopos ("[{0}] ERROR: {1}" -f $subcarpetas[$i].Name, $_.Exception.Message)
                }
            }
        } else {
            if ($null -ne $script:OnProgresoTopos) {
                & $script:OnProgresoTopos ("Procesando carpeta: " + (Split-Path $RutaObjetivo -Leaf)) 10
            }
            try {
                Procesar-SubcarpetaTopos (Get-Item -LiteralPath $RutaObjetivo)
            } catch {
                $script:ToposStats.Errores++
                Add-MensajeTopos ("ERROR: " + $_.Exception.Message)
            }
        }

        if ($null -ne $script:OnProgresoTopos) { & $script:OnProgresoTopos "Finalizando..." 100 }
    }
    # --- Vigilancia automática (equivalente a --watch) ---
    $global:WatchRutaTopos = $null
    $global:WatchUltimoTopos = @{}
    $global:WatchTimersTopos = @{}
    $global:WatchWatcherTopos = $null
    $global:OnProgresoVigilancia = $null

    function Resolver-SubcarpetaVigilanciaTopos {
        param([string]$RutaEvento, [string]$RutaRaiz)

        try {
            $raiz = [System.IO.Path]::GetFullPath($RutaRaiz).TrimEnd('\')
            $ruta = [System.IO.Path]::GetFullPath($RutaEvento)
            if ($ruta.StartsWith($raiz + '\', [System.StringComparison]::OrdinalIgnoreCase)) {
                $relativo = $ruta.Substring($raiz.Length + 1)
                $primera = ($relativo -split '[\\/]')[0]
                if ($primera) {
                    $candidata = Join-Path $raiz $primera
                    if (Test-Path -LiteralPath $candidata -PathType Container) { return $candidata }
                }
            }
        } catch {}

        if (Test-Path -LiteralPath $RutaEvento -PathType Leaf) {
            return (Split-Path ([System.IO.Path]::GetFullPath($RutaEvento)) -Parent)
        }
        return [System.IO.Path]::GetFullPath($RutaEvento)
    }

    function Test-TienePdfToposEnCarpeta {
        param([string]$RutaCarpeta)

        try {
            if (-not (Test-Path -LiteralPath $RutaCarpeta -PathType Container)) { return $false }
            $pdfTopos = Get-ChildItem -LiteralPath $RutaCarpeta -File -Filter 'PT*.pdf' -ErrorAction SilentlyContinue | Select-Object -First 1
            return ($null -ne $pdfTopos)
        } catch { return $false }
    }

    function Ejecutar-BarridoInicialVigilanciaTopos {
        param([string]$RutaRaiz)

        if (-not (Test-Path -LiteralPath $RutaRaiz -PathType Container)) { return }
        if ($null -eq $script:ToposStats) { Inicializar-EstadisticasTopos }

        $subcarpetas = @(Get-ChildItem -LiteralPath $RutaRaiz -Directory -Force -ErrorAction SilentlyContinue)
        foreach ($sub in $subcarpetas) {
            if ($sub.Name -like 'Rev_*') { continue }
            try {
                if (Test-TienePdfToposEnCarpeta $sub.FullName) {
                    Add-MensajeTopos ("[VIGILANCIA] Procesando por vigilancia: " + $sub.Name)
                    if ($null -ne $script:OnProgresoTopos) { & $script:OnProgresoTopos ("Procesando por vigilancia: " + $sub.Name) 0 }
                    Procesar-SubcarpetaTopos $sub
                    Add-MensajeTopos ("[VIGILANCIA] Vigilancia al día: " + $sub.Name)
                    if ($null -ne $script:OnProgresoTopos) { & $script:OnProgresoTopos ("Vigilancia al día: " + $sub.Name) 100 }
                } else {
                    foreach ($archivo in @(Get-ChildItem -LiteralPath $sub.FullName -File -Force -ErrorAction SilentlyContinue)) {
                        [void](Mover-ArchivoSueltoARevTopos $archivo $sub.FullName)
                    }
                }
            } catch {
                $script:ToposStats.Errores++
                Add-MensajeTopos ("[VIGILANCIA] " + $_.Exception.Message)
                if ($null -ne $script:OnProgresoTopos) { & $script:OnProgresoTopos ("Error en vigilancia: " + $_.Exception.Message) 0 }
            }
        }
    }

    function Mover-ArchivoSueltoARevTopos {
        param([System.IO.FileInfo]$Archivo, [string]$RutaCarpeta)

        if ($null -eq $Archivo -or -not $Archivo.Exists) { return $false }
        if (Test-EsArchivoIgnoradoTopos $Archivo) { return $false }
        if ($Archivo.Name -like '__*') { return $false }

        $rutaCarpetaNormalizada = [System.IO.Path]::GetFullPath($RutaCarpeta).TrimEnd('\')
        $nombreCarpeta = [System.IO.Path]::GetFileName($rutaCarpetaNormalizada)

        $padreArchivo = [System.IO.Path]::GetDirectoryName([System.IO.Path]::GetFullPath($Archivo.FullName)).TrimEnd('\')
        if (-not $padreArchivo.Equals($rutaCarpetaNormalizada, [System.StringComparison]::OrdinalIgnoreCase)) { return $false }

        $coincidenciaSufijo = [regex]::Match($nombreCarpeta, '_([^_].*)$')
        if (-not $coincidenciaSufijo.Success) { return $false }

        $nombreRev = 'Rev_' + $coincidenciaSufijo.Groups[1].Value
        $rutaRev = Join-Path $rutaCarpetaNormalizada $nombreRev
        $destino = Join-Path $rutaRev $Archivo.Name
        try {
            $creada = -not (Test-Path -LiteralPath $rutaRev -PathType Container)
            if ($creada) { New-Item -Path $rutaRev -ItemType Directory -Force | Out-Null }
            if (Test-Path -LiteralPath $destino) { Remove-Item -LiteralPath $destino -Force }
            Move-Item -LiteralPath $Archivo.FullName -Destination $destino -Force
            if ($creada) { Add-MensajeTopos ("[VIGILANCIA] Creada carpeta: {0}" -f $nombreRev) }
            Add-MensajeTopos ("[VIGILANCIA] Archivo suelto guardado en: {0}\{1}" -f $nombreRev, $Archivo.Name)
            if ($null -ne $script:OnProgresoTopos) {
                & $script:OnProgresoTopos ("Guardado en {0}: {1}" -f $nombreRev, $Archivo.Name) 100
            }
            return $true
        } catch {
            if ($null -eq $script:ToposStats) { Inicializar-EstadisticasTopos }
            $script:ToposStats.Errores++
            Add-MensajeTopos ("[VIGILANCIA] AVISO: no se pudo mover '{0}' a Rev: {1}" -f $Archivo.Name, $_.Exception.Message)
            return $false
        }
    }

    function Procesar-EventoVigilanciaTopos {
        param([string]$RutaEvento)

        $raiz = $global:WatchRutaTopos
        if (-not $raiz) { return }

        $item = Get-Item -LiteralPath $RutaEvento -ErrorAction SilentlyContinue
        if ($null -eq $item -or $item.PSIsContainer) { return }
        if (Test-EsArchivoIgnoradoTopos $item) { return }

        # Los eventos dentro de una carpeta Rev_* son salidas ya organizadas.
        $padreEvento = Split-Path ([System.IO.Path]::GetFullPath($RutaEvento)) -Parent
        if ([System.IO.Path]::GetFileName($padreEvento) -like 'Rev_*') { return }

        $sub = Resolver-SubcarpetaVigilanciaTopos $RutaEvento $raiz
        if (-not (Test-Path -LiteralPath $sub -PathType Container)) { return }

        # Las carpetas con PDF 'PT...' se reservan para TOPOS; las demás van directo a Rev_<sufijo>.
        if (-not (Test-TienePdfToposEnCarpeta $sub)) {
            if (Mover-ArchivoSueltoARevTopos $item $sub) { return }
        }

        $ahora = Get-Date
        $ultimo = $null
        if ($global:WatchUltimoTopos.ContainsKey($sub)) { $ultimo = [datetime]$global:WatchUltimoTopos[$sub] }
        if ($null -ne $ultimo -and ($ahora - $ultimo).TotalSeconds -lt 1.5) { return }
        $global:WatchUltimoTopos[$sub] = $ahora

        if ($global:WatchTimersTopos.ContainsKey($sub)) {
            try { $global:WatchTimersTopos[$sub].Stop(); $global:WatchTimersTopos[$sub].Dispose() } catch {}
        }

        $timer = New-Object System.Windows.Forms.Timer
        $timer.Interval = 1200
        $timer | Add-Member -NotePropertyName RutaTopos -NotePropertyValue $sub -Force

        $accion = [System.EventHandler]{
            param($sender, $e)
            $rutaDestino = $sender.RutaTopos
            try {
                $sender.Stop()
                if ($rutaDestino -and (Test-Path -LiteralPath $rutaDestino -PathType Container)) {
                    if ($null -eq $script:ToposStats) { Inicializar-EstadisticasTopos }
                    if ($null -ne $global:OnProgresoVigilancia) { $script:OnProgresoTopos = $global:OnProgresoVigilancia }
                    Add-MensajeTopos ("[VIGILANCIA] Procesando por vigilancia: " + (Split-Path $rutaDestino -Leaf))
                    if ($null -ne $script:OnProgresoTopos) { & $script:OnProgresoTopos ("Procesando por vigilancia: " + (Split-Path $rutaDestino -Leaf)) 0 }
                    Procesar-SubcarpetaTopos (Get-Item -LiteralPath $rutaDestino)
                    Add-MensajeTopos ("[VIGILANCIA] Vigilancia al día: " + (Split-Path $rutaDestino -Leaf))
                    if ($null -ne $script:OnProgresoTopos) { & $script:OnProgresoTopos ("Vigilancia al día: " + (Split-Path $rutaDestino -Leaf)) 100 }
                }
            } catch {
                if ($null -eq $script:ToposStats) { Inicializar-EstadisticasTopos }
                $script:ToposStats.Errores++
                Add-MensajeTopos ("[VIGILANCIA] " + $_.Exception.Message)
                if ($null -ne $script:OnProgresoTopos) { & $script:OnProgresoTopos ("Error en vigilancia: " + $_.Exception.Message) 0 }
            }
        }

        $timer.add_Tick($accion)
        $global:WatchTimersTopos[$sub] = $timer
        $timer.Start()
    }

    function Detener-VigilanciaTopos {
        if ($null -ne $global:WatchWatcherTopos) {
            try { $global:WatchWatcherTopos.EnableRaisingEvents = $false } catch {}
            try { $global:WatchWatcherTopos.Dispose() } catch {}
            $global:WatchWatcherTopos = $null
        }
        foreach ($clave in @($global:WatchTimersTopos.Keys)) {
            try { $global:WatchTimersTopos[$clave].Stop(); $global:WatchTimersTopos[$clave].Dispose() } catch {}
        }
        $global:WatchTimersTopos.Clear()
        $global:WatchUltimoTopos.Clear()
        $global:WatchRutaTopos = $null
    }
    # FIN HELPERS TOPOS

    # --- Controles ---
    $btnRuta = New-Object System.Windows.Forms.Button; $btnRuta.Location = New-Object System.Drawing.Point(60, 10); $btnRuta.Size = New-Object System.Drawing.Size(130, 25); $btnRuta.Text = "Cambiar Carpeta"; $btnRuta.BackColor = [System.Drawing.Color]::LightGray; $btnRuta.FlatStyle = "Flat"
    $btnToggleExplorer = New-Object System.Windows.Forms.Button; $btnToggleExplorer.Location = New-Object System.Drawing.Point(200, 10); $btnToggleExplorer.Size = New-Object System.Drawing.Size(180, 25); $btnToggleExplorer.Text = "Explorar >"; $btnToggleExplorer.BackColor = [System.Drawing.Color]::LightSteelBlue; $btnToggleExplorer.FlatStyle = "Flat"
    $lblRutaActual = New-Object System.Windows.Forms.Label; $lblRutaActual.Location = New-Object System.Drawing.Point(60, 40); $lblRutaActual.Size = New-Object System.Drawing.Size(320, 20); $lblRutaActual.Text = $global:RutaTrabajo; $lblRutaActual.AutoEllipsis = $true

    $groupFiles = New-Object System.Windows.Forms.GroupBox; $groupFiles.Text = " 1. Extensiones para Clasificacion "; $groupFiles.Location = New-Object System.Drawing.Point(60, 65); $groupFiles.Size = New-Object System.Drawing.Size(320, 150)
    $chkPdf = New-Object System.Windows.Forms.CheckBox; $chkPdf.Text = ".pdf"; $chkPdf.Location = New-Object System.Drawing.Point(20, 30); $chkPdf.Checked = $true
    $chkXlsx = New-Object System.Windows.Forms.CheckBox; $chkXlsx.Text = ".xlsx"; $chkXlsx.Location = New-Object System.Drawing.Point(20, 60)
    $chkDwg = New-Object System.Windows.Forms.CheckBox; $chkDwg.Text = ".dwg"; $chkDwg.Location = New-Object System.Drawing.Point(160, 30)
    $chkZip = New-Object System.Windows.Forms.CheckBox; $chkZip.Text = ".zip"; $chkZip.Location = New-Object System.Drawing.Point(160, 60)
    $chkRar = New-Object System.Windows.Forms.CheckBox; $chkRar.Text = ".rar"; $chkRar.Location = New-Object System.Drawing.Point(160, 90)
    $chkDocx = New-Object System.Windows.Forms.CheckBox; $chkDocx.Text = ".docx"; $chkDocx.Location = New-Object System.Drawing.Point(20, 90)
    $btnClean = New-Object System.Windows.Forms.Button; $btnClean.Text = "Limpiar Todo"; $btnClean.Location = New-Object System.Drawing.Point(160, 115); $btnClean.Size = New-Object System.Drawing.Size(140, 23)
    $groupFiles.Controls.AddRange(@($chkPdf, $chkXlsx, $chkDwg, $chkZip, $chkRar, $chkDocx, $btnClean))

    $groupPreview = New-Object System.Windows.Forms.GroupBox; $groupPreview.Text = " Explorador de Archivos de la Carpeta "; $groupPreview.Location = New-Object System.Drawing.Point(410, 65); $groupPreview.Size = New-Object System.Drawing.Size(360, 540)
    $listaArchivos = New-Object System.Windows.Forms.ListBox; $listaArchivos.Location = New-Object System.Drawing.Point(15, 25); $listaArchivos.Size = New-Object System.Drawing.Size(330, 450); $listaArchivos.Font = $fontText
    $btnActualizarLista = New-Object System.Windows.Forms.Button; $btnActualizarLista.Text = "Refrescar Lista"; $btnActualizarLista.Location = New-Object System.Drawing.Point(15, 490); $btnActualizarLista.Size = New-Object System.Drawing.Size(100, 30); $btnActualizarLista.FlatStyle = "Flat"
    $btnAbrirVista = New-Object System.Windows.Forms.Button; $btnAbrirVista.Text = "Abrir Documento"; $btnAbrirVista.Location = New-Object System.Drawing.Point(125, 490); $btnAbrirVista.Size = New-Object System.Drawing.Size(220, 30); $btnAbrirVista.Font = $fontBtn; $btnAbrirVista.BackColor = [System.Drawing.Color]::LightSkyBlue; $btnAbrirVista.FlatStyle = "Flat"
    $groupPreview.Controls.AddRange(@($listaArchivos, $btnActualizarLista, $btnAbrirVista))

    function Get-SelectedExtensions {
        $e = @()
        if ($chkPdf.Checked)  { $e += ".pdf" }
        if ($chkXlsx.Checked) { $e += ".xlsx" }
        if ($chkDwg.Checked)  { $e += ".dwg" }
        if ($chkZip.Checked)  { $e += ".zip" }
        if ($chkRar.Checked)  { $e += ".rar" }
        if ($chkDocx.Checked) { $e += ".docx" }
        return $e
    }

    function Actualizar-ListaArchivos {
        $listaArchivos.Items.Clear()
        if (Test-Path -LiteralPath $global:RutaTrabajo) {
            $archivos = Get-ChildItem -LiteralPath $global:RutaTrabajo -File
            foreach ($arch in $archivos) { [void]$listaArchivos.Items.Add($arch.Name) }
        }
    }

    $btnToggleExplorer.Add_Click({
        if ($form.Width -gt 500) {
            $form.Width = 360; $btnToggleExplorer.Text = "Explorar >"
        } else {
            $form.Width = 700; $btnToggleExplorer.Text = "< Ocultar"; Actualizar-ListaArchivos
        }
    })

    $btnClean.Add_Click({ $chkPdf.Checked = $false; $chkXlsx.Checked = $false; $chkDwg.Checked = $false; $chkZip.Checked = $false; $chkRar.Checked = $false; $chkDocx.Checked = $false })

    $btnRuta.Add_Click({
        $folderBrowser = New-Object System.Windows.Forms.FolderBrowserDialog; $folderBrowser.SelectedPath = $global:RutaTrabajo
        if ($folderBrowser.ShowDialog() -eq 'OK') { 
            $global:RutaTrabajo = $folderBrowser.SelectedPath; $lblRutaActual.Text = $global:RutaTrabajo; Actualizar-ListaArchivos 
        }
    })

    $listaArchivos.Add_DoubleClick({ $btnAbrirVista.PerformClick() })
    $btnActualizarLista.Add_Click({ Actualizar-ListaArchivos })

    $btnAbrirVista.Add_Click({
        if ($listaArchivos.SelectedItem) {
            $rutaArchivo = Join-Path $global:RutaTrabajo $listaArchivos.SelectedItem
            if (Test-Path -LiteralPath $rutaArchivo) { Invoke-Item -LiteralPath $rutaArchivo }
        } else { [void][System.Windows.Forms.MessageBox]::Show("Selecciona un archivo de la lista.") }
    })

    $btnCrear = New-Object System.Windows.Forms.Button; $btnCrear.Location = New-Object System.Drawing.Point(60,225); $btnCrear.Size = New-Object System.Drawing.Size(320,45); $btnCrear.Text = "1. CREAR CARPETAS (ESTRUCTURA)"; $btnCrear.Font = $fontBtn; $btnCrear.BackColor = [System.Drawing.Color]::LightSteelBlue; $btnCrear.FlatStyle = "Flat"
    $btnCrear.Add_Click({
        $ruta = $global:RutaTrabajo
        $exts = Get-SelectedExtensions; $errores = 0
        $form.Enabled = $false
        try {
            Get-ChildItem -LiteralPath $ruta -File | Where-Object { $exts -contains $_.Extension.ToLower() } | ForEach-Object {
                $nuevaCarpeta = Join-Path $ruta $_.BaseName
                if ((Test-Path -LiteralPath $nuevaCarpeta) -eq $false) { try { New-Item -Path $nuevaCarpeta -ItemType Directory -Force | Out-Null } catch { $errores++ } }
            }
        } finally { $form.Enabled = $true }
        Actualizar-ListaArchivos
        if ($errores -gt 0) { [void][System.Windows.Forms.MessageBox]::Show("Estructura actualizada con errores.") } else { [void][System.Windows.Forms.MessageBox]::Show("Estructura de carpetas actualizada.") }
    })

    $btnMover = New-Object System.Windows.Forms.Button; $btnMover.Location = New-Object System.Drawing.Point(60,280); $btnMover.Size = New-Object System.Drawing.Size(320,45); $btnMover.Text = "2. CLASIFICAR ARCHIVOS (MOVER)"; $btnMover.Font = $fontBtn; $btnMover.BackColor = [System.Drawing.Color]::DarkSeaGreen; $btnMover.FlatStyle = "Flat"
    $btnMover.Add_Click({
        $ruta = $global:RutaTrabajo
        $exts = Get-SelectedExtensions; $global:HistorialAcciones.Clear(); $errores = 0; $omitidos = 0
        $form.Enabled = $false
        try {
            Get-ChildItem -LiteralPath $ruta -File | Where-Object { $exts -contains $_.Extension.ToLower() } | ForEach-Object {
                $target = Join-Path $ruta $_.BaseName
                if (Test-Path -LiteralPath $target) {
                    $destPath = Join-Path $target $_.Name
                    if (Test-Path -LiteralPath $destPath) { $omitidos++; return }
                    try { Move-Item -LiteralPath $_.FullName -Destination $target -Force -ErrorAction Stop; $historialObj = New-Object PSObject -Property @{ Tipo = "Mover"; Origen = $_.FullName; Destino = $destPath }; $global:HistorialAcciones.Add($historialObj) } catch { $errores++ }
                }
            }
        } finally { $form.Enabled = $true }
        Actualizar-ListaArchivos
        if ($errores -gt 0 -or $omitidos -gt 0) { [void][System.Windows.Forms.MessageBox]::Show("Archivos clasificados con incidencias.`nErrores: $errores`nOmitidos (ya existian en destino): $omitidos") } else { [void][System.Windows.Forms.MessageBox]::Show("Archivos clasificados.") }
    })

    $btnUndo = New-Object System.Windows.Forms.Button; $btnUndo.Location = New-Object System.Drawing.Point(60,335); $btnUndo.Size = New-Object System.Drawing.Size(320,35); $btnUndo.Text = "<< DESHACER ULTIMA ACCION"; $btnUndo.Font = $fontBtn; $btnUndo.BackColor = [System.Drawing.Color]::LightSalmon; $btnUndo.FlatStyle = "Flat"
    $btnUndo.Add_Click({
        if ($global:HistorialAcciones.Count -eq 0) { [void][System.Windows.Forms.MessageBox]::Show("Nada que deshacer."); return }
        $errores = 0
        $form.Enabled = $false
        try {
            foreach ($item in $global:HistorialAcciones) {
                if (Test-Path -LiteralPath $item.Destino) {
                    try {
                        if ($item.Tipo -eq "Mover") {
                            if (Test-Path -LiteralPath $item.Origen) { $errores++; continue }
                            Move-Item -LiteralPath $item.Destino -Destination $item.Origen -Force
                        }
                        elseif ($item.Tipo -eq "Clonar") { Remove-Item -LiteralPath $item.Destino -Force }
                        elseif ($item.Tipo -eq "Renombrar") {
                            if (Test-Path -LiteralPath $item.Origen) { $errores++; continue }
                            Rename-Item -LiteralPath $item.Destino -NewName (Split-Path $item.Origen -Leaf) -Force
                        }
                    } catch { $errores++ }
                }
            }
        } finally { $form.Enabled = $true }
        $global:HistorialAcciones.Clear(); Actualizar-ListaArchivos
        if ($errores -gt 0) { [void][System.Windows.Forms.MessageBox]::Show("Accion revertida parcialmente. Archivos con conflicto (ya existian en el destino original): $errores") } else { [void][System.Windows.Forms.MessageBox]::Show("Accion revertida correctamente.") }
    })

    $btnClonar = New-Object System.Windows.Forms.Button; $btnClonar.Location = New-Object System.Drawing.Point(60,380); $btnClonar.Size = New-Object System.Drawing.Size(320,45); $btnClonar.Text = "3. REPLICAR ARCHIVO MAESTRO"; $btnClonar.Font = $fontBtn; $btnClonar.BackColor = [System.Drawing.Color]::Khaki; $btnClonar.FlatStyle = "Flat"
    $btnClonar.Add_Click({
        $inputUser = [Microsoft.VisualBasic.Interaction]::InputBox("Nombre archivo (default .pdf), o nombre + extension:", "Clonador", "")
        if ($inputUser) {
            $nom = $inputUser; if (($inputUser -like "*.*") -eq $false) { $nom = $inputUser + ".pdf" }
            $pathOri = Join-Path $global:RutaTrabajo $nom
            if (Test-Path -LiteralPath $pathOri) {
                $ruta = $global:RutaTrabajo
                $global:HistorialAcciones.Clear(); $errores = 0
                $form.Enabled = $false
                try {
                    $carpetas = Get-ChildItem -LiteralPath $ruta -Directory
                    foreach ($dir in $carpetas) {
                        $dest = Join-Path $dir.FullName $nom
                        try { Copy-Item -LiteralPath $pathOri -Destination $dest -Force -ErrorAction Stop; $historialObj = New-Object PSObject -Property @{ Tipo = "Clonar"; Origen = $pathOri; Destino = $dest }; $global:HistorialAcciones.Add($historialObj) } catch { $errores++ }
                    }
                } finally { $form.Enabled = $true }
                if ($errores -gt 0) { [void][System.Windows.Forms.MessageBox]::Show("Replicacion completada con errores: $errores") } else { [void][System.Windows.Forms.MessageBox]::Show("Archivo replicado.") }
            } else { [void][System.Windows.Forms.MessageBox]::Show("ERROR: No se encontro el archivo.", "Error", 0, [System.Windows.Forms.MessageBoxIcon]::Error) }
        }
    })

    $groupNombres = New-Object System.Windows.Forms.GroupBox; $groupNombres.Text = " 4. Gestor de Nombres (Archivos y Carpetas) "; $groupNombres.Location = New-Object System.Drawing.Point(60, 435); $groupNombres.Size = New-Object System.Drawing.Size(320, 115) 
    $btnAddText = New-Object System.Windows.Forms.Button; $btnAddText.Text = "+ Añadir Sufijo"; $btnAddText.Location = New-Object System.Drawing.Point(15, 25); $btnAddText.Size = New-Object System.Drawing.Size(140, 35); $btnAddText.Font = $fontBtn; $btnAddText.BackColor = [System.Drawing.Color]::PaleGreen; $btnAddText.FlatStyle = "Flat"
    $btnDelText = New-Object System.Windows.Forms.Button; $btnDelText.Text = "- Quitar Sufijo"; $btnDelText.Location = New-Object System.Drawing.Point(165, 25); $btnDelText.Size = New-Object System.Drawing.Size(140, 35); $btnDelText.Font = $fontBtn; $btnDelText.BackColor = [System.Drawing.Color]::LightPink; $btnDelText.FlatStyle = "Flat"
    $btnDelTextDir = New-Object System.Windows.Forms.Button; $btnDelTextDir.Text = "- Quitar Sufijo a CARPETAS"; $btnDelTextDir.Location = New-Object System.Drawing.Point(15, 68); $btnDelTextDir.Size = New-Object System.Drawing.Size(290, 35); $btnDelTextDir.Font = $fontBtn; $btnDelTextDir.BackColor = [System.Drawing.Color]::Gold; $btnDelTextDir.FlatStyle = "Flat"

    $btnAddText.Add_Click({
        $exts = Get-SelectedExtensions; if ($exts.Count -eq 0) { return }
        $inputUser = [Microsoft.VisualBasic.Interaction]::InputBox("Texto para AÑADIR al final de los archivos:", "Agregar Sufijo", "")
        if ($inputUser) {
            $ruta = $global:RutaTrabajo
            $global:HistorialAcciones.Clear(); $contador = 0; $fallos = 0
            $form.Enabled = $false
            try {
                Get-ChildItem -LiteralPath $ruta -File | Where-Object { $exts -contains $_.Extension.ToLower() } | ForEach-Object {
                    $nuevoNombre = $_.BaseName + $inputUser + $_.Extension; $destPath = Join-Path $ruta $nuevoNombre
                    if (Test-Path -LiteralPath $destPath) { $fallos++; return }
                    try { Rename-Item -LiteralPath $_.FullName -NewName $nuevoNombre -Force -ErrorAction Stop; $historialObj = New-Object PSObject -Property @{ Tipo = "Renombrar"; Origen = $_.FullName; Destino = $destPath }; $global:HistorialAcciones.Add($historialObj); $contador++ } catch { $fallos++ }
                }
            } finally { $form.Enabled = $true }
            Actualizar-ListaArchivos
            if ($fallos -gt 0) { [void][System.Windows.Forms.MessageBox]::Show("Sufijo añadido a $contador archivo(s). Omitidos por colision: $fallos") } else { [void][System.Windows.Forms.MessageBox]::Show("Sufijo añadido a $contador archivo(s).") }
        }
    })

    $btnDelText.Add_Click({
        $exts = Get-SelectedExtensions; if ($exts.Count -eq 0) { return }
        $inputUser = [Microsoft.VisualBasic.Interaction]::InputBox("Texto exacto a QUITAR de los archivos:", "Eliminar Sufijo", "")
        if ($inputUser) {
            $ruta = $global:RutaTrabajo
            $global:HistorialAcciones.Clear(); $contador = 0; $fallos = 0
            $form.Enabled = $false
            try {
                Get-ChildItem -LiteralPath $ruta -File | Where-Object { $exts -contains $_.Extension.ToLower() } | ForEach-Object {
                    if ($_.BaseName.EndsWith($inputUser)) {
                        $nuevoNombreBase = $_.BaseName.Substring(0, $_.BaseName.Length - $inputUser.Length)
                        $nuevoNombre = $nuevoNombreBase + $_.Extension; $destPath = Join-Path $ruta $nuevoNombre
                        if (Test-Path -LiteralPath $destPath) { $fallos++; return }
                        try { Rename-Item -LiteralPath $_.FullName -NewName $nuevoNombre -Force -ErrorAction Stop; $historialObj = New-Object PSObject -Property @{ Tipo = "Renombrar"; Origen = $_.FullName; Destino = $destPath }; $global:HistorialAcciones.Add($historialObj); $contador++ } catch { $fallos++ }
                    }
                }
            } finally { $form.Enabled = $true }
            Actualizar-ListaArchivos
            if ($fallos -gt 0) { [void][System.Windows.Forms.MessageBox]::Show("Sufijo eliminado de $contador archivo(s). Omitidos por colision: $fallos") } else { [void][System.Windows.Forms.MessageBox]::Show("Sufijo eliminado de $contador archivo(s).") }
        }
    })

    $btnDelTextDir.Add_Click({
        $inputUser = [Microsoft.VisualBasic.Interaction]::InputBox("Texto exacto a QUITAR del nombre de las carpetas:", "Eliminar Sufijo en Carpetas", "")
        if ($inputUser) {
            $ruta = $global:RutaTrabajo
            $global:HistorialAcciones.Clear(); $contador = 0; $fallos = 0
            $form.Enabled = $false
            try {
                Get-ChildItem -LiteralPath $ruta -Directory | ForEach-Object {
                    if ($_.Name.EndsWith($inputUser)) {
                        $nuevoNombre = $_.Name.Substring(0, $_.Name.Length - $inputUser.Length); $destPath = Join-Path $ruta $nuevoNombre
                        if (Test-Path -LiteralPath $destPath) { $fallos++; return }
                        try { Rename-Item -LiteralPath $_.FullName -NewName $nuevoNombre -Force -ErrorAction Stop; $historialObj = New-Object PSObject -Property @{ Tipo = "Renombrar"; Origen = $_.FullName; Destino = $destPath }; $global:HistorialAcciones.Add($historialObj); $contador++ } catch { $fallos++ }
                    }
                }
            } finally { $form.Enabled = $true }
            Actualizar-ListaArchivos
            if ($fallos -gt 0) { [void][System.Windows.Forms.MessageBox]::Show("Sufijo eliminado de $contador carpeta(s). Omitidos por colision: $fallos") } else { [void][System.Windows.Forms.MessageBox]::Show("Sufijo eliminado de $contador carpeta(s).") }
        }
    })
    $groupNombres.Controls.AddRange(@($btnAddText, $btnDelText, $btnDelTextDir))

    $btnExportar = New-Object System.Windows.Forms.Button; $btnExportar.Location = New-Object System.Drawing.Point(60, 560); $btnExportar.Size = New-Object System.Drawing.Size(320, 45); $btnExportar.Text = "5. EXPORTAR DIRECTORIO A EXCEL (CSV)"; $btnExportar.Font = $fontBtn; $btnExportar.BackColor = [System.Drawing.Color]::Plum; $btnExportar.FlatStyle = "Flat"
    $btnExportar.Add_Click({
        $outputFile = Join-Path $global:RutaTrabajo "Lista_Separada.csv"
        try {
            $archivos = Get-ChildItem -LiteralPath $global:RutaTrabajo -File | Where-Object { $_.Name -ne "Lista_Separada.csv" } | Select-Object @{ Name = "Nombre"; Expression = { $_.BaseName } }, @{ Name = "Extensión"; Expression = { $_.Extension } }
            $carpetas = Get-ChildItem -LiteralPath $global:RutaTrabajo -Directory | Select-Object @{ Name = "Nombre"; Expression = { $_.Name } }, @{ Name = "Extensión"; Expression = { "Carpeta" } }
            $datos = @(); if ($archivos) { $datos += $archivos }; if ($carpetas) { $datos += $carpetas }
            $datos | Export-Csv -Path $outputFile -NoTypeInformation -Encoding UTF8 -Delimiter ";"
            Actualizar-ListaArchivos; [void][System.Windows.Forms.MessageBox]::Show("Exportacion generada en: Lista_Separada.csv")
        } catch { [void][System.Windows.Forms.MessageBox]::Show("Error. Comprueba que el CSV no este abierto.") }
    })

    $btnExtraer = New-Object System.Windows.Forms.Button; $btnExtraer.Location = New-Object System.Drawing.Point(60, 615); $btnExtraer.Size = New-Object System.Drawing.Size(320, 45); $btnExtraer.Text = "6. EXTRAER TODOS LOS ARCHIVOS"; $btnExtraer.Font = $fontBtn; $btnExtraer.BackColor = [System.Drawing.Color]::LightCoral; $btnExtraer.FlatStyle = "Flat"
    $btnExtraer.Add_Click({
        $confirmacion = [System.Windows.Forms.MessageBox]::Show("¿Estas seguro de extraer todos los documentos de las subcarpetas hacia la carpeta raiz?", "Confirmar Extraccion", [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Question)
        if ($confirmacion -eq 'Yes') {
            $ruta = $global:RutaTrabajo
            $global:HistorialAcciones.Clear(); $errores = 0; $movidos = 0
            $form.Enabled = $false
            try {
                $archivosEnSub = Get-ChildItem -LiteralPath $ruta -Recurse -File | Where-Object { $_.Directory.FullName.TrimEnd('\') -ne $ruta.TrimEnd('\') }
                foreach ($arch in $archivosEnSub) {
                    $destPath = Join-Path $ruta $arch.Name
                    if (Test-Path -LiteralPath $destPath) {
                        $numeroAzar = Get-Random -Maximum 9999
                        $destPath = Join-Path $ruta ($arch.BaseName + "_copia_" + $numeroAzar + $arch.Extension)
                        if (Test-Path -LiteralPath $destPath) { $errores++; return }
                    }
                    try { Move-Item -LiteralPath $arch.FullName -Destination $destPath -Force -ErrorAction Stop; $historialObj = New-Object PSObject -Property @{ Tipo = "Mover"; Origen = $arch.FullName; Destino = $destPath }; $global:HistorialAcciones.Add($historialObj); $movidos++ } catch { $errores++ }
                }
            } finally { $form.Enabled = $true }
            Actualizar-ListaArchivos; [void][System.Windows.Forms.MessageBox]::Show("Extraccion completada.`nArchivos extraidos: $movidos`nErrores/Omitidos: $errores")
        }
    })

    # ==========================================================
    # 💥 FUNCIÓN DEFINITIVA: 7. SEPARAR PÁGINAS DE PDF
    # ==========================================================
    $btnSepararPDF = New-Object System.Windows.Forms.Button
    $btnSepararPDF.Location = New-Object System.Drawing.Point(60, 670)
    $btnSepararPDF.Size = New-Object System.Drawing.Size(320, 45)
    $btnSepararPDF.Text = "7. SEPARAR PDF (GRUPOS DE HOJAS)"
    $btnSepararPDF.Font = $fontBtn
    $btnSepararPDF.BackColor = [System.Drawing.Color]::FromArgb(76, 175, 80)
    $btnSepararPDF.FlatStyle = "Flat"
    
    $btnSepararPDF.Add_Click({
        $archivoOriginal = ""
        if ($listaArchivos.SelectedItem -and $listaArchivos.SelectedItem.ToString().EndsWith(".pdf")) {
            $archivoOriginal = Join-Path $global:RutaTrabajo $listaArchivos.SelectedItem.ToString()
        } else {
            $objDialog = New-Object System.Windows.Forms.OpenFileDialog
            $objDialog.Filter = "Archivos PDF (*.pdf)|*.pdf"
            $objDialog.InitialDirectory = $global:RutaTrabajo
            if ($objDialog.ShowDialog() -eq "OK") { $archivoOriginal = $objDialog.FileName }
        }

        if (-not $archivoOriginal -or -not (Test-Path -LiteralPath $archivoOriginal)) {
            [void][System.Windows.Forms.MessageBox]::Show("Por favor, selecciona un archivo PDF válido.", "Error", 0, [System.Windows.Forms.MessageBoxIcon]::Error)
            return
        }

        $hojasPorArchivoStr = [Microsoft.VisualBasic.Interaction]::InputBox("¿De cuantas hojas sera cada archivo a separar? (1 = una hoja por archivo):", "Hojas por Archivo", "1")
        if (-not $hojasPorArchivoStr) { return }

        $hojasPorArchivo = 0
        if ((-not [int]::TryParse($hojasPorArchivoStr, [ref]$hojasPorArchivo)) -or $hojasPorArchivo -lt 1) {
            [void][System.Windows.Forms.MessageBox]::Show("La cantidad de hojas debe ser un numero entero mayor o igual a 1.", "Error", 0, [System.Windows.Forms.MessageBoxIcon]::Error)
            return
        }

        $prefijoSalida = [Microsoft.VisualBasic.Interaction]::InputBox("Ingresa el prefijo para el nombre de salida:", "Prefijo de Salida", "1002-03-C-CC-001-1400-CA-RS-")
        if (-not $prefijoSalida) { return }

        $sufijoStr = [Microsoft.VisualBasic.Interaction]::InputBox("Sufijo: numero correlativo inicial.`nEjemplo: 1 dara 00001, luego 00002, 00003, etc. (avanza por archivo, no por hoja):", "Sufijo / Correlativo Inicial", "1")
        if (-not $sufijoStr) { return }

        $numeroInicio = 0
        if ((-not [int]::TryParse($sufijoStr, [ref]$numeroInicio)) -or $numeroInicio -lt 0) {
            [void][System.Windows.Forms.MessageBox]::Show("El sufijo debe ser un numero entero valido (0 o mayor).", "Error", 0, [System.Windows.Forms.MessageBoxIcon]::Error)
            return
        }

        # --- CREAR VENTANA EMERGENTE DE PROGRESO ---
        $formProgreso = New-Object System.Windows.Forms.Form
        $formProgreso.Text = "Procesando PDF..."
        $formProgreso.Size = New-Object System.Drawing.Size(350, 130)
        $formProgreso.StartPosition = "CenterScreen"
        $formProgreso.FormBorderStyle = "FixedDialog"
        $formProgreso.ControlBox = $false # Evita que el usuario cierre la ventana a la fuerza
        $formProgreso.TopMost = $true
        $formProgreso.BackColor = $script:ColorPanel

        $lblProgreso = New-Object System.Windows.Forms.Label
        $lblProgreso.Location = New-Object System.Drawing.Point(20, 20)
        $lblProgreso.Size = New-Object System.Drawing.Size(300, 20)
        $lblProgreso.Text = "Iniciando proceso..."
        $lblProgreso.Font = $fontText; $lblProgreso.ForeColor = $script:ColorTexto

        $barraProgreso = New-Object System.Windows.Forms.ProgressBar
        $barraProgreso.Location = New-Object System.Drawing.Point(20, 45)
        $barraProgreso.Size = New-Object System.Drawing.Size(295, 25)
        $barraProgreso.Style = [System.Windows.Forms.ProgressBarStyle]::Continuous

        $formProgreso.Controls.Add($lblProgreso)
        $formProgreso.Controls.Add($barraProgreso)

        $formProgreso.Show()
        [System.Windows.Forms.Application]::DoEvents()

        $form.Enabled = $false
        $reader = $null
        try {
            $carpetaDestino = Split-Path $archivoOriginal -Parent
            
            # ---------------------------------------------------------
            # LIBRERÍAS PDF INCRUSTADAS (sin descargas en tiempo de ejecución)
            # ---------------------------------------------------------
            [void](Asegurar-LibreriasPDF -Etiqueta $lblProgreso -Barra $barraProgreso)
            
            # --- PROCESO PDF ---
            $lblProgreso.Text = "Leyendo archivo PDF..."
            [System.Windows.Forms.Application]::DoEvents()

            $reader = New-Object iTextSharp.text.pdf.PdfReader($archivoOriginal)
            $totalPaginas = $reader.NumberOfPages
            $paginaActual = 0
            $totalArchivos = [int][Math]::Ceiling($totalPaginas / [double]$hojasPorArchivo)
            $archivosGenerados = 0
            $correlativo = $numeroInicio

            $indicePagina = 1
            while ($indicePagina -le $totalPaginas) {
                $paginaActual = $indicePagina
                $nombreArchivo = "{0}{1:D5}.pdf" -f $prefijoSalida, $correlativo
                $rutaSalida = Join-Path $carpetaDestino $nombreArchivo

                # Nunca sobrescribir un archivo ya generado
                if (Test-Path -LiteralPath $rutaSalida) {
                    $sufijoLibre = 1
                    do {
                        $rutaSalida = Join-Path $carpetaDestino ("{0}{1:D5}_{2}.pdf" -f $prefijoSalida, $correlativo, $sufijoLibre)
                        $sufijoLibre++
                    } while (Test-Path -LiteralPath $rutaSalida)
                }

                $hastaPagina = [Math]::Min($indicePagina + $hojasPorArchivo - 1, $totalPaginas)
                $hojasEnArchivo = ($hastaPagina - $indicePagina) + 1

                $document = $null
                $fs = $null
                try {
                    $document = New-Object iTextSharp.text.Document($reader.GetPageSizeWithRotation($indicePagina))
                    $fs = New-Object System.IO.FileStream($rutaSalida, [System.IO.FileMode]::CreateNew)
                    $copy = New-Object iTextSharp.text.pdf.PdfCopy($document, $fs)
                    $document.Open()
                    for ($pag = $indicePagina; $pag -le $hastaPagina; $pag++) {
                        $paginaActual = $pag
                        $importedPage = $copy.GetImportedPage($reader, $pag)
                        $copy.AddPage($importedPage)
                    }
                    $document.Close()
                    $fs.Close()
                } finally {
                    # Cierre seguro: si algo fallo, no dejar el PDF original ni los archivos bloqueados
                    if ($null -ne $document) { try { $document.Close() } catch { } }
                    if ($null -ne $fs) { try { $fs.Dispose() } catch { } }
                }

                $archivosGenerados++
                $correlativo++
                $indicePagina += $hojasPorArchivo

                # Actualizar ventana emergente (progreso por archivos)
                $porcentaje = [int](($archivosGenerados / $totalArchivos) * 100)
                if ($porcentaje -gt 100) { $porcentaje = 100 }
                $barraProgreso.Value = $porcentaje
                $lblProgreso.Text = "Generando archivo $archivosGenerados de $totalArchivos ($porcentaje%)"
                [System.Windows.Forms.Application]::DoEvents()
            }

            Actualizar-ListaArchivos

            # Cerrar la ventana de progreso antes del mensaje final
            if (-not $formProgreso.IsDisposed) { $formProgreso.Close(); $formProgreso.Dispose() }

            [void][System.Windows.Forms.MessageBox]::Show("Separacion completada.`n`nArchivos generados: $totalArchivos`nHojas por archivo: $hojasPorArchivo`nTotal de hojas procesadas: $totalPaginas`n`nCorrelativos: $numeroInicio hasta $($correlativo - 1)", "Exito!", 0, [System.Windows.Forms.MessageBoxIcon]::Information)

        } catch {
            [void][System.Windows.Forms.MessageBox]::Show("Ocurrio el siguiente error en la pagina ${paginaActual}:`n`n$($_.Exception.Message)", "Proceso Interrumpido", 0, [System.Windows.Forms.MessageBoxIcon]::Error)
        } finally {
            # Liberar el PDF original siempre, aunque falle a mitad del proceso
            if ($null -ne $reader) { try { $reader.Close() } catch { } }
            if ($null -ne $formProgreso -and -not $formProgreso.IsDisposed) { $formProgreso.Close(); $formProgreso.Dispose() }
            $form.Enabled = $true
        }
    })

    # ==========================================================
    # 8. PROCESAR TOPOS (UNIR PDFs PT + ADJUNTOS, ZIP RESTO)
    # ==========================================================
    $btnTopos = New-Object System.Windows.Forms.Button
    $btnTopos.Location = New-Object System.Drawing.Point(60, 715)
    $btnTopos.Size = New-Object System.Drawing.Size(320, 45)
    $btnTopos.Text = "8. PROCESAR TOPOS (UNIR PDF + ZIP)"
    $btnTopos.Font = $fontBtn
    $btnTopos.BackColor = [System.Drawing.Color]::FromArgb(255, 152, 0)
    $btnTopos.FlatStyle = "Flat"

    $btnTopos.Add_Click({
        $rutaTopos = $global:RutaTrabajo
        if (-not (Test-Path -LiteralPath $rutaTopos -PathType Container)) {
            [void][System.Windows.Forms.MessageBox]::Show("Selecciona una carpeta válida antes de continuar.", "Error", 0, [System.Windows.Forms.MessageBoxIcon]::Error)
            return
        }

        $confirmacion = [System.Windows.Forms.MessageBox]::Show(
            "Se procesarán las subcarpetas de:`n$rutaTopos`n`nPor cada carpeta se unirán los PDF 'PT...' con sus adjuntos en un PDF con el nombre exacto de la carpeta; el resto se comprimirá en un ZIP con ese mismo nombre y se ELIMINARÁN los originales sueltos.`n`nSi el nombre de la carpeta lleva sufijo (por ejemplo _B), el PDF y el ZIP se guardarán dentro de una subcarpeta Rev_B.`n`n¿Deseas continuar?",
            "Confirmar Procesar Topos",
            [System.Windows.Forms.MessageBoxButtons]::YesNo,
            [System.Windows.Forms.MessageBoxIcon]::Question
        )
        if ($confirmacion -ne 'Yes') { return }

        Inicializar-EstadisticasTopos

        $formProgresoTopos = New-Object System.Windows.Forms.Form
        $formProgresoTopos.Text = "Procesando Topos..."
        $formProgresoTopos.Size = New-Object System.Drawing.Size(420, 160)
        $formProgresoTopos.StartPosition = "CenterScreen"
        $formProgresoTopos.FormBorderStyle = "FixedDialog"
        $formProgresoTopos.ControlBox = $false
        $formProgresoTopos.TopMost = $true
        $formProgresoTopos.BackColor = $script:ColorPanel

        $lblProgresoTopos = New-Object System.Windows.Forms.Label
        $lblProgresoTopos.Location = New-Object System.Drawing.Point(20, 20)
        $lblProgresoTopos.Size = New-Object System.Drawing.Size(370, 45)
        $lblProgresoTopos.Text = "Iniciando proceso..."
        $lblProgresoTopos.Font = $fontText; $lblProgresoTopos.ForeColor = $script:ColorTexto

        $barraProgresoTopos = New-Object System.Windows.Forms.ProgressBar
        $barraProgresoTopos.Location = New-Object System.Drawing.Point(20, 75)
        $barraProgresoTopos.Size = New-Object System.Drawing.Size(365, 25)
        $barraProgresoTopos.Style = [System.Windows.Forms.ProgressBarStyle]::Continuous

        $formProgresoTopos.Controls.Add($lblProgresoTopos)
        $formProgresoTopos.Controls.Add($barraProgresoTopos)
        $formProgresoTopos.Show()
        [System.Windows.Forms.Application]::DoEvents()

        $script:OnProgresoTopos = {
            param($texto, $porcentaje)
            if (-not $formProgresoTopos.IsDisposed) {
                $lblProgresoTopos.Text = $texto
                if ($porcentaje -lt 0) { $porcentaje = 0 }
                if ($porcentaje -gt 100) { $porcentaje = 100 }
                $barraProgresoTopos.Value = $porcentaje
                [System.Windows.Forms.Application]::DoEvents()
            }
        }

        $form.Enabled = $false
        $resumenTopos = $null
        try {
            Procesar-RutaTopos $rutaTopos
            Actualizar-ListaArchivos
        } catch {
            $script:ToposStats.Errores++
            Add-MensajeTopos ("ERROR general: " + $_.Exception.Message)
        } finally {
            $script:OnProgresoTopos = $null
            if (-not $formProgresoTopos.IsDisposed) { $formProgresoTopos.Close(); $formProgresoTopos.Dispose() }
            $form.Enabled = $true

            $mensajes = $script:ToposStats.Mensajes
            $detalle = ""
            $maximo = [Math]::Min(12, $mensajes.Count)
            for ($i = 0; $i -lt $maximo; $i++) { $detalle += "`n- " + $mensajes[$i] }
            if ($mensajes.Count -gt $maximo) { $detalle += "`n... y " + ($mensajes.Count - $maximo) + " línea(s) más." }

            $resumenTopos = "Proceso finalizado.`n`n" +
                "Carpetas procesadas: $($script:ToposStats.Subcarpetas)`n" +
                "PDFs generados:     $($script:ToposStats.Pdf)`n" +
                "ZIPs generados:     $($script:ToposStats.Zip)`n" +
                "Omitidas:           $($script:ToposStats.Omitidas)`n" +
                "Errores/avisos:     $($script:ToposStats.Errores)`n" + $detalle
        }

        [void][System.Windows.Forms.MessageBox]::Show($resumenTopos, "Procesar Topos", 0, [System.Windows.Forms.MessageBoxIcon]::Information)
    })

    # ==========================================================
    # 9. VIGILANCIA AUTOMÁTICA DE TOPOS
    # ==========================================================
    $btnVigilar = New-Object System.Windows.Forms.Button
    $btnVigilar.Location = New-Object System.Drawing.Point(60, 765)
    $btnVigilar.Size = New-Object System.Drawing.Size(320, 35)
    $btnVigilar.Text = "9  VIGILANCIA`nAUTOMÁTICA"
    $btnVigilar.Font = $fontBtn
    $btnVigilar.BackColor = [System.Drawing.Color]::FromArgb(33, 150, 243)
    $btnVigilar.FlatStyle = "Flat"

    $lblVigilancia = New-Object System.Windows.Forms.Label
    $lblVigilancia.Location = New-Object System.Drawing.Point(60, 803)
    $lblVigilancia.Size = New-Object System.Drawing.Size(320, 18)
    $lblVigilancia.Text = "Vigilancia: DESACTIVADA"
    $lblVigilancia.Font = $fontText
    $lblVigilancia.ForeColor = [System.Drawing.Color]::DimGray

    $btnVigilar.Add_Click({
        if ($null -ne $global:WatchWatcherTopos) {
            Detener-VigilanciaTopos
            Escribir-LogVigilancia "Vigilancia detenida."
            $script:OnProgresoTopos = $null
            $lblVigilancia.Text = "Vigilancia: DESACTIVADA"
            $btnVigilar.Text = "9  VIGILANCIA`nAUTOMÁTICA"
            $btnVigilar.BackColor = [System.Drawing.Color]::FromArgb(33, 150, 243)
            Actualizar-ListaArchivos
            [void][System.Windows.Forms.MessageBox]::Show("Vigilancia detenida.", "Vigilancia Topos", 0, [System.Windows.Forms.MessageBoxIcon]::Information)
            return
        }

        $raizVigilar = $global:RutaTrabajo
        if (-not (Test-Path -LiteralPath $raizVigilar -PathType Container)) {
            [void][System.Windows.Forms.MessageBox]::Show("Selecciona una carpeta válida antes de activar la vigilancia.", "Error", 0, [System.Windows.Forms.MessageBoxIcon]::Error)
            return
        }

        $confirmacion = [System.Windows.Forms.MessageBox]::Show(
            "Se vigilará:`n$raizVigilar`n`nCuando lleguen archivos nuevos a una subcarpeta, se unirán los PDF 'PT...', se comprimirá el resto en ZIP y se ELIMINARÁN los originales sueltos, sin preguntar uno por uno.`n`nLa vigilancia decide por carpeta: si hay PDF 'PT...', se procesa TOPOS y el resultado se guarda en Rev_<sufijo>; si no los hay, se crea Rev_<sufijo> y se mueven ahí todos los archivos sueltos de la raíz.`n`n¿Activar la vigilancia automática?",
            "Activar Vigilancia Topos",
            [System.Windows.Forms.MessageBoxButtons]::YesNo,
            [System.Windows.Forms.MessageBoxIcon]::Question
        )
        if ($confirmacion -ne 'Yes') { return }

        if ($null -eq $script:ToposStats) { Inicializar-EstadisticasTopos }

        $global:WatchRutaTopos = $raizVigilar
        $global:WatchUltimoTopos = @{}
        $global:WatchTimersTopos = @{}

        $global:OnProgresoVigilancia = {
            param($texto, $porcentaje)
            if (-not $lblVigilancia.IsDisposed) {
                $lblVigilancia.Text = $texto
                [System.Windows.Forms.Application]::DoEvents()
            }
        }
        $script:OnProgresoTopos = $global:OnProgresoVigilancia

        $watcher = New-Object System.IO.FileSystemWatcher
        $watcher.Path = $raizVigilar
        $watcher.IncludeSubdirectories = $true
        $watcher.Filter = "*.*"
        $watcher.NotifyFilter = [System.IO.NotifyFilters]::FileName -bor [System.IO.NotifyFilters]::DirectoryName -bor [System.IO.NotifyFilters]::LastWrite
        $watcher.InternalBufferSize = 65536
        $watcher.SynchronizingObject = $form

        $handlerCreado = [System.IO.FileSystemEventHandler]{
            param($sender, $e)
            Procesar-EventoVigilanciaTopos $e.FullPath
        }
        $handlerRenombrado = [System.IO.RenamedEventHandler]{
            param($sender, $e)
            Procesar-EventoVigilanciaTopos $e.FullPath
        }
        $watcher.add_Created($handlerCreado)
        $watcher.add_Renamed($handlerRenombrado)

        $global:WatchWatcherTopos = $watcher
        try {
            $watcher.EnableRaisingEvents = $true
        } catch {
            Detener-VigilanciaTopos
            [void][System.Windows.Forms.MessageBox]::Show("No se pudo activar la vigilancia: $($_.Exception.Message)", "Error", 0, [System.Windows.Forms.MessageBoxIcon]::Error)
            return
        }

        Ejecutar-BarridoInicialVigilanciaTopos $raizVigilar
        Escribir-LogVigilancia "Vigilancia ACTIVA en: $raizVigilar"

        $lblVigilancia.Text = "Vigilancia ACTIVA en: $raizVigilar"
        $btnVigilar.Text = "9  DETENER`nVIGILANCIA"
        $btnVigilar.BackColor = [System.Drawing.Color]::FromArgb(244, 67, 54)
        [void][System.Windows.Forms.MessageBox]::Show("Vigilancia activa.`n`nSe revisó el árbol existente y los archivos que lleguen a las subcarpetas se procesarán automáticamente.", "Vigilancia Topos", 0, [System.Windows.Forms.MessageBoxIcon]::Information)
    })

    # --- Botones Inferiores ---
    $btnLicencia = New-Object System.Windows.Forms.Button; $btnLicencia.Location = New-Object System.Drawing.Point(60, 825); $btnLicencia.Size = New-Object System.Drawing.Size(155, 25); $btnLicencia.Text = "Gestionar Licencia"; $btnLicencia.FlatStyle = "Flat"
    $btnAbout = New-Object System.Windows.Forms.Button; $btnAbout.Location = New-Object System.Drawing.Point(225, 825); $btnAbout.Size = New-Object System.Drawing.Size(155, 25); $btnAbout.Text = "Creditos"; $btnAbout.FlatStyle = "Flat"

    $btnLicencia.Add_Click({
        $infoActual = Leer-Licencia
        $detalleVencimiento = $infoActual.Vencimiento.ToString("dd-MM-yyyy")
        if ($infoActual.Permanente) { $detalleVencimiento = "NUNCA (PERMANENTE)" }
        $estadoLic = $infoActual.Estado
        $mensajeEstado = "ESTADO ACTUAL DE TU LICENCIA:`n---------------------------------------`nPlan: $estadoLic`nExpira el: $detalleVencimiento`n---------------------------------------`n`n¿Deseas ingresar una nueva clave para renovar o mejorar tu licencia?"
        $respuesta = [System.Windows.Forms.MessageBox]::Show($mensajeEstado, "Membresia", [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Information)
        
        if ($respuesta -eq 'Yes') {
            $textoCaja = "Ingresa tu nueva clave de producto:"
            $intentoClave = [Microsoft.VisualBasic.Interaction]::InputBox($textoCaja, "Actualizar Licencia", "")
            if ($intentoClave) {
                $exito = Procesar-Clave $intentoClave
                if ($exito) { Actualizar-TituloVentana } else { [void][System.Windows.Forms.MessageBox]::Show("Clave incorrecta.", "Error", 0, [System.Windows.Forms.MessageBoxIcon]::Error) }
            }
        }
    })

    $groupAbout = New-Object System.Windows.Forms.GroupBox; $groupAbout.Text = " Informacion del Desarrollador "; $groupAbout.Location = New-Object System.Drawing.Point(60, 860); $groupAbout.Size = New-Object System.Drawing.Size(320, 110); $groupAbout.BackColor = [System.Drawing.Color]::White; $groupAbout.Visible = $false
    $lblNombre = New-Object System.Windows.Forms.Label; $lblNombre.Text = "Juan Pablo Sepulveda Saavedra"; $lblNombre.Location = New-Object System.Drawing.Point(15, 25); $lblNombre.Size = New-Object System.Drawing.Size(290, 20); $lblNombre.Font = $fontTitle; $lblNombre.ForeColor = [System.Drawing.Color]::MidnightBlue
    $lblCargo = New-Object System.Windows.Forms.Label; $lblCargo.Text = "Ingeniero en Informatica"; $lblCargo.Location = New-Object System.Drawing.Point(15, 50); $lblCargo.Size = New-Object System.Drawing.Size(290, 20); $lblCargo.Font = $fontText
    $lblMail = New-Object System.Windows.Forms.Label; $lblMail.Text = "jpsepulvedas@gmail.com"; $lblMail.Location = New-Object System.Drawing.Point(15, 75); $lblMail.Size = New-Object System.Drawing.Size(290, 20); $lblMail.Font = $fontMail; $lblMail.ForeColor = [System.Drawing.Color]::DimGray
    $groupAbout.Controls.AddRange(@($lblNombre, $lblCargo, $lblMail))

    $btnAbout.Add_Click({
        if ($groupAbout.Visible) { $form.Size = New-Object System.Drawing.Size($form.Width, 760); $groupAbout.Visible = $false; $btnAbout.Text = "Ver Creditos" } 
        else { $form.Size = New-Object System.Drawing.Size($form.Width, 870); $groupAbout.Visible = $true; $btnAbout.Text = "Ocultar Creditos" }
    })

    $btnSalir = New-Object System.Windows.Forms.Button; $btnSalir.Location = New-Object System.Drawing.Point(170, 860); $btnSalir.Size = New-Object System.Drawing.Size(100, 30); $btnSalir.Text = "Cerrar"; $btnSalir.Add_Click({ $form.Close() })

    # ==========================================================
    # RENOVACIÓN VISUAL - 3 TEMAS: WIN11 OSCURO / CLARO / WIN95 CLÁSICO
    # ==========================================================
    $script:TemaActual = 'Oscuro'
    $btnTema = New-Object System.Windows.Forms.Button
    $btnTema.Text = "TEMA: CLARO"

    if (-not ('TemaClasicoWin' -as [type])) {
        Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class TemaClasicoWin {
    [DllImport("uxtheme.dll", EntryPoint = "SetWindowTheme", CharSet = CharSet.Unicode)]
    public static extern int SetWindowThemeOff(IntPtr hwnd, string subAppName, string idList);
    [DllImport("uxtheme.dll", EntryPoint = "SetWindowTheme", CharSet = CharSet.Unicode)]
    public static extern int SetWindowThemeOn(IntPtr hwnd, IntPtr subAppName, IntPtr idList);
}
'@
    }
    function Set-EstiloClasico {
        param([System.Windows.Forms.Control]$Control)
        try { [void][TemaClasicoWin]::SetWindowThemeOff($Control.Handle, ' ', ' ') } catch {}
    }
    function Set-EstiloModerno {
        param([System.Windows.Forms.Control]$Control)
        try { [void][TemaClasicoWin]::SetWindowThemeOn($Control.Handle, [IntPtr]::Zero, [IntPtr]::Zero) } catch {}
    }

    function Set-BordeRedondeado {
        param([System.Windows.Forms.Button]$Boton, [int]$Radio = 8)
        try {
            $ancho = $Boton.Width
            $alto = $Boton.Height
            $d = [Math]::Min($Radio * 2, [Math]::Min($ancho, $alto))
            $ruta = New-Object System.Drawing.Drawing2D.GraphicsPath
            $ruta.AddArc(0, 0, $d, $d, 180, 90)
            $ruta.AddArc($ancho - $d, 0, $d, $d, 270, 90)
            $ruta.AddArc($ancho - $d, $alto - $d, $d, $d, 0, 90)
            $ruta.AddArc(0, $alto - $d, $d, $d, 90, 90)
            $ruta.CloseFigure()
            $Boton.Region = New-Object System.Drawing.Region($ruta)
        } catch {}
    }

    $form.Font = New-Object System.Drawing.Font("Segoe UI", 8, [System.Drawing.FontStyle]::Regular)
    $form.StartPosition = "CenterScreen"
    $form.FormBorderStyle = "FixedDialog"
    $form.MaximizeBox = $false
    $form.ShowIcon = $false

    # --- Cabecera compacta ---
    $header = New-Object System.Windows.Forms.Panel
    $header.Dock = [System.Windows.Forms.DockStyle]::Top
    $header.Height = 60

    $lineaAcento = New-Object System.Windows.Forms.Panel
    $lineaAcento.Location = New-Object System.Drawing.Point(0, 57)
    $lineaAcento.Size = New-Object System.Drawing.Size(360, 3)
    $lineaAcento.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right

    $lblTituloApp = New-Object System.Windows.Forms.Label
    $lblTituloApp.Location = New-Object System.Drawing.Point(16, 8)
    $lblTituloApp.Size = New-Object System.Drawing.Size(160, 22)
    $lblTituloApp.Text = "GESTOR DOCUMENTAL PRO"
    $lblTituloApp.Font = New-Object System.Drawing.Font("Segoe UI", 11, [System.Drawing.FontStyle]::Bold)
    $lblTituloApp.BackColor = [System.Drawing.Color]::Transparent

    $lblSubtituloApp = New-Object System.Windows.Forms.Label
    $lblSubtituloApp.Location = New-Object System.Drawing.Point(16, 34)
    $lblSubtituloApp.Size = New-Object System.Drawing.Size(170, 16)
    $lblSubtituloApp.Text = "Organización de documentos"
    $lblSubtituloApp.Font = New-Object System.Drawing.Font("Segoe UI", 7, [System.Drawing.FontStyle]::Regular)
    $lblSubtituloApp.BackColor = [System.Drawing.Color]::Transparent

    $header.Controls.AddRange(@($lineaAcento, $lblTituloApp, $lblSubtituloApp))

    # --- Menú compacto en baldosas ---
    $btnTema.Location = New-Object System.Drawing.Point(182, 16)
    $btnTema.Size = New-Object System.Drawing.Size(104, 26)
    $btnToggleExplorer.Location = New-Object System.Drawing.Point(288, 16)
    $btnToggleExplorer.Size = New-Object System.Drawing.Size(64, 26)

    $btnRuta.Location = New-Object System.Drawing.Point(16, 70)
    $btnRuta.Size = New-Object System.Drawing.Size(120, 26)
    $lblRutaActual.Location = New-Object System.Drawing.Point(144, 70)
    $lblRutaActual.Size = New-Object System.Drawing.Size(196, 26)
    $lblRutaActual.Font = New-Object System.Drawing.Font("Segoe UI", 7, [System.Drawing.FontStyle]::Regular)
    $lblRutaActual.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft

    $groupFiles.Location = New-Object System.Drawing.Point(16, 106)
    $groupFiles.Size = New-Object System.Drawing.Size(328, 108)
    $chkPdf.Location = New-Object System.Drawing.Point(16, 24)
    $chkXlsx.Location = New-Object System.Drawing.Point(120, 24)
    $chkDwg.Location = New-Object System.Drawing.Point(224, 24)
    $chkZip.Location = New-Object System.Drawing.Point(16, 50)
    $chkRar.Location = New-Object System.Drawing.Point(120, 50)
    $chkDocx.Location = New-Object System.Drawing.Point(224, 50)
    $btnClean.Location = New-Object System.Drawing.Point(224, 78)
    $btnClean.Size = New-Object System.Drawing.Size(110, 22)

    $btnCrear.Location = New-Object System.Drawing.Point(16, 222)
    $btnMover.Location = New-Object System.Drawing.Point(174, 222)
    $btnClonar.Location = New-Object System.Drawing.Point(16, 280)
    $btnExportar.Location = New-Object System.Drawing.Point(174, 280)
    $btnExtraer.Location = New-Object System.Drawing.Point(16, 338)
    $btnSepararPDF.Location = New-Object System.Drawing.Point(174, 338)
    $btnTopos.Location = New-Object System.Drawing.Point(16, 396)
    $btnVigilar.Location = New-Object System.Drawing.Point(174, 396)
    foreach ($b in @($btnCrear, $btnMover, $btnClonar, $btnExportar, $btnExtraer, $btnSepararPDF, $btnTopos, $btnVigilar)) {
        $b.Size = New-Object System.Drawing.Size(150, 50)
    }
    $lblVigilancia.Location = New-Object System.Drawing.Point(174, 448)
    $lblVigilancia.Size = New-Object System.Drawing.Size(150, 14)

    $btnUndo.Location = New-Object System.Drawing.Point(16, 466)
    $btnUndo.Size = New-Object System.Drawing.Size(328, 26)
    $btnUndo.Text = "<<  DESHACER"

    $groupNombres.Location = New-Object System.Drawing.Point(16, 500)
    $groupNombres.Size = New-Object System.Drawing.Size(328, 86)
    $btnAddText.Location = New-Object System.Drawing.Point(12, 24)
    $btnAddText.Size = New-Object System.Drawing.Size(150, 28)
    $btnDelText.Location = New-Object System.Drawing.Point(166, 24)
    $btnDelText.Size = New-Object System.Drawing.Size(150, 28)
    $btnDelTextDir.Location = New-Object System.Drawing.Point(12, 56)
    $btnDelTextDir.Size = New-Object System.Drawing.Size(304, 24)

    $btnLicencia.Location = New-Object System.Drawing.Point(16, 594)
    $btnLicencia.Size = New-Object System.Drawing.Size(130, 26)
    $btnAbout.Location = New-Object System.Drawing.Point(154, 594)
    $btnAbout.Size = New-Object System.Drawing.Size(70, 26)
    $btnSalir.Location = New-Object System.Drawing.Point(232, 594)
    $btnSalir.Size = New-Object System.Drawing.Size(100, 26)
    $groupAbout.Location = New-Object System.Drawing.Point(16, 628)
    $groupAbout.Size = New-Object System.Drawing.Size(328, 92)
    $lblNombre.Location = New-Object System.Drawing.Point(12, 22)
    $lblNombre.Size = New-Object System.Drawing.Size(300, 18)
    $lblCargo.Location = New-Object System.Drawing.Point(12, 46)
    $lblCargo.Size = New-Object System.Drawing.Size(300, 18)
    $lblMail.Location = New-Object System.Drawing.Point(12, 70)
    $lblMail.Size = New-Object System.Drawing.Size(300, 18)

    $groupPreview.Location = New-Object System.Drawing.Point(360, 70)
    $groupPreview.Size = New-Object System.Drawing.Size(340, 650)
    $listaArchivos.Location = New-Object System.Drawing.Point(12, 24)
    $listaArchivos.Size = New-Object System.Drawing.Size(316, 580)
    $btnActualizarLista.Location = New-Object System.Drawing.Point(12, 610)
    $btnActualizarLista.Size = New-Object System.Drawing.Size(100, 28)
    $btnAbrirVista.Location = New-Object System.Drawing.Point(120, 610)
    $btnAbrirVista.Size = New-Object System.Drawing.Size(208, 28)

    $btnCrear.Text = "1  CREAR`nCARPETAS"
    $btnMover.Text = "2  CLASIFICAR`nARCHIVOS"
    $btnClonar.Text = "3  REPLICAR`nMAESTRO"
    $btnExportar.Text = "5  EXPORTAR`nEXCEL"
    $btnExtraer.Text = "6  EXTRAER`nARCHIVOS"
    $btnSepararPDF.Text = "7  SEPARAR`nPDF"
    $btnTopos.Text = "8  PROCESAR`nTOPOS"
    $btnVigilar.Text = "9  VIGILANCIA`nAUTOMÁTICA"
    $btnLicencia.Text = "Licencia"
    $btnAbout.Text = "Créditos"
    $btnSalir.Text = "Cerrar"

    $botones = @($btnRuta, $btnTema, $btnToggleExplorer, $btnClean, $btnCrear, $btnMover, $btnClonar, $btnExportar, $btnExtraer, $btnSepararPDF, $btnTopos, $btnVigilar, $btnUndo, $btnAddText, $btnDelText, $btnDelTextDir, $btnLicencia, $btnAbout, $btnSalir, $btnActualizarLista, $btnAbrirVista)
    # --- Ayuda rápida: explicación de cada control al pasar el mouse ---
    $toolTip = New-Object System.Windows.Forms.ToolTip
    $toolTip.InitialDelay = 250
    $toolTip.ReshowDelay = 100
    $toolTip.AutoPopDelay = 6000
    $toolTip.ShowAlways = $true
    $script:ToolTipPrincipal = $toolTip

    $explicaciones = @{
        $btnRuta            = "Elige la carpeta de trabajo donde están los documentos."
        $btnTema            = "Cambia el aspecto: Win11 oscuro, Win11 claro o clásico Win95."
        $btnToggleExplorer  = "Muestra u oculta la lista de archivos de la carpeta."
        $btnClean           = "Desmarca todas las extensiones seleccionadas."
        $btnCrear           = "Crea una carpeta con el nombre de cada archivo seleccionado."
        $btnMover           = "Mueve cada archivo a la carpeta que tiene su mismo nombre."
        $btnClonar          = "Copia un archivo maestro dentro de todas las subcarpetas."
        $btnExportar        = "Genera Lista_Separada.csv con el inventario de archivos y carpetas."
        $btnExtraer         = "Sube a la carpeta raíz todos los archivos que están en subcarpetas."
        $btnSepararPDF      = "Separa un PDF en grupos de páginas (elige el archivo o selecciónalo en la lista)."
        $btnTopos           = "Une los PDF de TOPOS y crea un ZIP con todos los archivos de la carpeta."
        $btnVigilar         = "Vigilancia por carpeta: revisa el árbol al activar; si hay PDF 'PT...', procesa TOPOS; si no, crea Rev_<sufijo> y mueve ahí los archivos sueltos de la raíz."
        $btnUndo            = "Revierte la última acción: mover, clonar o renombrar."
        $btnAddText         = "Añade al final del nombre de los archivos el texto que indiques."
        $btnDelText         = "Quita del nombre de los archivos el texto que indiques."
        $btnDelTextDir      = "Quita del nombre de las carpetas el texto que indiques."
        $btnLicencia        = "Consulta el estado de la licencia o activa una nueva clave."
        $btnAbout           = "Muestra u oculta los créditos del programa."
        $btnSalir           = "Cierra la aplicación."
        $btnActualizarLista = "Vuelve a leer la carpeta y refresca la lista de archivos."
        $btnAbrirVista      = "Abre el archivo seleccionado con su programa predeterminado."
    }
    foreach ($control in $explicaciones.Keys) {
        $toolTip.SetToolTip($control, $explicaciones[$control])
    }
    foreach ($c in @($chkPdf, $chkXlsx, $chkDwg, $chkZip, $chkRar, $chkDocx)) {
        $toolTip.SetToolTip($c, "Incluir archivos $($c.Text) en las operaciones.")
    }
    $toolTip.SetToolTip($listaArchivos, "Selecciona un archivo para abrirlo o separar su PDF.")


    function Aplicar-Tema {
        $esClasico = ($script:TemaActual -eq 'Clasico')
        $grisClasico = [System.Drawing.Color]::FromArgb(192, 192, 192)

        if ($script:TemaActual -eq 'Oscuro') {
            $script:ColorFondo = [System.Drawing.Color]::FromArgb(15, 23, 42)
            $script:ColorHeader = [System.Drawing.Color]::FromArgb(17, 24, 39)
            $script:ColorPanel = [System.Drawing.Color]::FromArgb(30, 41, 59)
            $script:ColorPanel2 = [System.Drawing.Color]::FromArgb(51, 65, 85)
            $script:ColorTexto = [System.Drawing.Color]::FromArgb(241, 245, 249)
            $script:ColorMuted = [System.Drawing.Color]::FromArgb(148, 163, 184)
            $script:ColorAcento = [System.Drawing.Color]::FromArgb(56, 189, 248)
            $script:ColorSecundario = [System.Drawing.Color]::FromArgb(71, 85, 105)
            $script:ColorSalir = [System.Drawing.Color]::FromArgb(51, 65, 85)
            $btnTema.Text = "TEMA: CLARO"
        } elseif ($script:TemaActual -eq 'Claro') {
            $script:ColorFondo = [System.Drawing.Color]::FromArgb(241, 245, 249)
            $script:ColorHeader = [System.Drawing.Color]::FromArgb(255, 255, 255)
            $script:ColorPanel = [System.Drawing.Color]::FromArgb(255, 255, 255)
            $script:ColorPanel2 = [System.Drawing.Color]::FromArgb(248, 250, 252)
            $script:ColorTexto = [System.Drawing.Color]::FromArgb(15, 23, 42)
            $script:ColorMuted = [System.Drawing.Color]::FromArgb(100, 116, 139)
            $script:ColorAcento = [System.Drawing.Color]::FromArgb(2, 132, 199)
            $script:ColorSecundario = [System.Drawing.Color]::FromArgb(100, 116, 139)
            $script:ColorSalir = [System.Drawing.Color]::FromArgb(71, 85, 105)
            $btnTema.Text = "TEMA: CLÁSICO"
        } else {
            $script:ColorFondo = $grisClasico
            $script:ColorHeader = $grisClasico
            $script:ColorPanel = $grisClasico
            $script:ColorPanel2 = [System.Drawing.Color]::White
            $script:ColorTexto = [System.Drawing.Color]::Black
            $script:ColorMuted = [System.Drawing.Color]::Black
            $script:ColorAcento = [System.Drawing.Color]::FromArgb(0, 0, 128)
            $script:ColorSecundario = $grisClasico
            $script:ColorSalir = $grisClasico
            $btnTema.Text = "TEMA: WIN11"
        }
        $script:TemaOscuro = ($script:TemaActual -eq 'Oscuro')

        if ($esClasico) {
            $fuenteUI = New-Object System.Drawing.Font("MS Sans Serif", 8, [System.Drawing.FontStyle]::Regular)
            $fuenteBold = New-Object System.Drawing.Font("MS Sans Serif", 8, [System.Drawing.FontStyle]::Bold)
            $fuenteTitulo = New-Object System.Drawing.Font("MS Sans Serif", 11, [System.Drawing.FontStyle]::Bold)
            $fuenteSub = New-Object System.Drawing.Font("MS Sans Serif", 7, [System.Drawing.FontStyle]::Regular)
        } else {
            $fuenteUI = New-Object System.Drawing.Font("Segoe UI", 8, [System.Drawing.FontStyle]::Regular)
            $fuenteBold = New-Object System.Drawing.Font("Segoe UI", 8, [System.Drawing.FontStyle]::Bold)
            $fuenteTitulo = New-Object System.Drawing.Font("Segoe UI", 11, [System.Drawing.FontStyle]::Bold)
            $fuenteSub = New-Object System.Drawing.Font("Segoe UI", 7, [System.Drawing.FontStyle]::Regular)
        }

        $form.Font = $fuenteUI
        $form.BackColor = $script:ColorFondo
        $header.BackColor = $script:ColorHeader
        $lineaAcento.BackColor = $script:ColorAcento
        $lineaAcento.Visible = -not $esClasico
        $lblTituloApp.Font = $fuenteTitulo
        $lblTituloApp.ForeColor = $script:ColorTexto
        $lblSubtituloApp.Font = $fuenteSub
        $lblSubtituloApp.ForeColor = $script:ColorMuted
        $lblRutaActual.Font = $fuenteUI
        $lblRutaActual.ForeColor = $script:ColorMuted
        $lblVigilancia.Font = $fuenteBold
        $lblVigilancia.ForeColor = $script:ColorAcento
        $lblNombre.ForeColor = $script:ColorTexto
        $lblCargo.ForeColor = $script:ColorMuted
        $lblMail.ForeColor = $script:ColorAcento

        foreach ($g in @($groupFiles, $groupPreview, $groupNombres, $groupAbout)) {
            $g.BackColor = $script:ColorPanel
            $g.ForeColor = $script:ColorTexto
            $g.Font = $fuenteBold
            if ($esClasico) {
                $g.FlatStyle = [System.Windows.Forms.FlatStyle]::System
                Set-EstiloClasico $g
            } else {
                $g.FlatStyle = [System.Windows.Forms.FlatStyle]::Standard
                Set-EstiloModerno $g
            }
        }
        foreach ($c in @($chkPdf, $chkXlsx, $chkDwg, $chkZip, $chkRar, $chkDocx)) {
            $c.BackColor = $script:ColorPanel
            $c.ForeColor = $script:ColorTexto
            $c.Font = $fuenteUI
            if ($esClasico) {
                $c.FlatStyle = [System.Windows.Forms.FlatStyle]::System
                Set-EstiloClasico $c
            } else {
                $c.FlatStyle = [System.Windows.Forms.FlatStyle]::Standard
                Set-EstiloModerno $c
            }
        }
        $listaArchivos.BackColor = $script:ColorPanel2
        $listaArchivos.ForeColor = $script:ColorTexto
        $listaArchivos.Font = $fuenteUI
        if ($esClasico) {
            $listaArchivos.BorderStyle = [System.Windows.Forms.BorderStyle]::Fixed3D
            Set-EstiloClasico $listaArchivos
        } else {
            $listaArchivos.BorderStyle = [System.Windows.Forms.BorderStyle]::None
            Set-EstiloModerno $listaArchivos
        }

        $mapaColores = @{
            $btnRuta            = $script:ColorSecundario
            $btnTema            = $script:ColorSecundario
            $btnToggleExplorer  = [System.Drawing.Color]::FromArgb(2, 132, 199)
            $btnClean           = $script:ColorSecundario
            $btnCrear           = [System.Drawing.Color]::FromArgb(37, 99, 235)
            $btnMover           = [System.Drawing.Color]::FromArgb(8, 145, 178)
            $btnClonar          = [System.Drawing.Color]::FromArgb(124, 58, 237)
            $btnExportar        = [System.Drawing.Color]::FromArgb(147, 51, 234)
            $btnExtraer         = [System.Drawing.Color]::FromArgb(234, 88, 12)
            $btnSepararPDF      = [System.Drawing.Color]::FromArgb(22, 163, 74)
            $btnTopos           = [System.Drawing.Color]::FromArgb(245, 158, 11)
            $btnVigilar         = [System.Drawing.Color]::FromArgb(14, 165, 233)
            $btnUndo            = [System.Drawing.Color]::FromArgb(220, 38, 38)
            $btnAddText         = [System.Drawing.Color]::FromArgb(5, 150, 105)
            $btnDelText         = [System.Drawing.Color]::FromArgb(219, 39, 119)
            $btnDelTextDir      = [System.Drawing.Color]::FromArgb(217, 119, 6)
            $btnLicencia        = $script:ColorSecundario
            $btnAbout           = $script:ColorSecundario
            $btnSalir           = $script:ColorSalir
            $btnActualizarLista = $script:ColorSecundario
            $btnAbrirVista      = [System.Drawing.Color]::FromArgb(37, 99, 235)
        }
        foreach ($b in $botones) {
            $b.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
            if ($esClasico) {
                $b.FlatStyle = [System.Windows.Forms.FlatStyle]::Standard
                $b.Region = $null
                $b.BackColor = $grisClasico
                $b.ForeColor = [System.Drawing.Color]::Black
                $b.Font = $fuenteBold
                $b.Cursor = [System.Windows.Forms.Cursors]::Default
                Set-EstiloClasico $b
            } else {
                if (-not $mapaColores.ContainsKey($b)) { continue }
                $b.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
                $b.FlatAppearance.BorderSize = 0
                $b.BackColor = $mapaColores[$b]
                $b.ForeColor = [System.Drawing.Color]::White
                $b.Font = $fuenteBold
                $b.Cursor = [System.Windows.Forms.Cursors]::Hand
                Set-BordeRedondeado $b 8
            }
        }
        if ($null -ne $global:WatchWatcherTopos) {
            if ($esClasico) { $btnVigilar.BackColor = $grisClasico }
            else { $btnVigilar.BackColor = [System.Drawing.Color]::FromArgb(244, 67, 54) }
        }
    }

    $btnTema.Add_Click({
        switch ($script:TemaActual) {
            'Oscuro' { $script:TemaActual = 'Claro' }
            'Claro'  { $script:TemaActual = 'Clasico' }
            default  { $script:TemaActual = 'Oscuro' }
        }
        Aplicar-Tema
    })

    Aplicar-Tema
    Actualizar-ListaArchivos

    # IMPORTANTE: Eliminé el antiguo $progresoPDF de este arreglo de controles
    $form.Controls.AddRange(@($btnRuta, $btnToggleExplorer, $btnTema, $lblRutaActual, $groupPreview, $groupFiles, $btnCrear, $btnMover, $btnClonar, $btnExportar, $btnExtraer, $btnSepararPDF, $btnTopos, $btnVigilar, $lblVigilancia, $btnUndo, $groupNombres, $btnLicencia, $btnAbout, $groupAbout, $btnSalir, $header))
    $btnTema.BringToFront()
    $btnToggleExplorer.BringToFront()
    $btnTema.BringToFront()
    $btnToggleExplorer.BringToFront()

    [void]$form.ShowDialog()
    $form.Dispose()
}