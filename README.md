# Gestor Documental Pro

Aplicación WinForms portable para organización documental, con TOPOS integrado en PowerShell puro.

Versión actual: **9.17** (`9.17.0.0` en el ejecutable).

> **Repositorio privado.** El código contiene el secreto HMAC y la tabla de claves de licencia. No publicar.

## Estructura

- `archivos bat/Organizador.ps1`: fuente usada para compilar el ejecutable.
- `Organizador.ps1`: copia generada automáticamente en la raíz. No editar a mano.
- `archivos bat/Actualizar-Version.ps1`: copia el fuente completo a la raíz, sincroniza la versión, valida sintaxis, respalda y compila.
- `archivos bat/JPS.ico`: icono del ejecutable.
- `procesar_topos.py`: referencia original de TOPOS. No se modifica ni se usa en runtime.

## Compilación

Requiere tener instalado el módulo `ps2exe` y estas DLLs en `%TEMP%\opencode\`:

- `BouncyCastle.Crypto.dll`
- `itextsharp.dll`

Desde la raíz del proyecto:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File 'archivos bat\Actualizar-Version.ps1' -Version 9.17
```

El script:

1. Copia `archivos bat\Organizador.ps1` a `Organizador.ps1`.
2. Actualiza `$script:VersionApp` en ambos `.ps1`.
3. Valida que no haya errores de sintaxis.
4. Cierra instancias abiertas de `GestorDocumentalPro`.
5. Crea un respaldo con timestamp del ejecutable anterior.
6. Genera `archivos bat\GestorDocumentalPro.exe` con las DLL incrustadas.

El ejecutable generado **no se versiona** en Git.

## Vigilancia automática

Al activar la vigilancia se hace un barrido inicial del árbol existente.

- Si la carpeta tiene PDF que empiezan con `PT...`: se procesa TOPOS y el PDF/ZIP final se guarda en `Rev_<sufijo>`.
- Si no tiene `PT...`: se crea `Rev_<sufijo>` y se mueven ahí todos los archivos sueltos de la raíz.
- Sufijo completo: `_0` → `Rev_0`, `_B` → `Rev_B`, `_B_0` → `Rev_B_0`.
- El nombre final de TOPOS es exactamente el nombre de la carpeta.

## Registro de vigilancia

Los movimientos se registran en:

```text
%TEMP%\GDP_Vigilancia.log
```

Incluye activación, detención, creación de `Rev_<sufijo>`, archivos movidos, procesamientos TOPOS y errores. Si supera 1 MB se rota a `GDP_Vigilancia.log.old`.

## Licencia

La licencia se amarra a `MachineGuid` de `HKLM` y se guarda con HMAC en `HKCU`. No es portable entre equipos.
