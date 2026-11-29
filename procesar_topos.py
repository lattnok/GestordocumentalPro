import argparse
import os
import re
import shutil
import time
import zipfile
from pathlib import Path

import pymupdf
from pypdf import PdfWriter


CARPETA_RAIZ_DEFECTO = r"C:\Users\CTRL DOCUMENTOS\Desktop\AUTOMATIZAR\TOPOS"
PATRON_PROTOCOLO = re.compile(r"(1002-\d{2}-[A-Z0-9-]+)")
ARCHIVOS_EXCLUIDOS = {"procesar_topos.py", "unir_dos_pdfs.py", "automatizar_protocolo.py", "ejecutar_flujo.py"}


def esperar_archivo_libre(ruta: Path, timeout: float = 15.0) -> bool:
    """Espera a que el archivo deje de estar bloqueado al copiarse o escribirse."""
    inicio = time.time()
    ultimo_tam = -1
    while time.time() - inicio < timeout:
        if not ruta.exists():
            time.sleep(0.3)
            continue
        try:
            tam = ruta.stat().st_size
            with open(ruta, "rb"):
                if tam > 0 and tam == ultimo_tam:
                    return True
                ultimo_tam = tam
        except PermissionError:
            pass
        time.sleep(0.4)
    return ruta.exists()


def extraer_protocolo_desde_pdf(ruta_pdf: Path) -> str:
    """Respaldo: busca el código de N° PROTOCOLO dentro del texto del PDF."""
    doc = pymupdf.open(ruta_pdf)
    try:
        texto_completo = [pagina.get_text("text") for pagina in doc]
        texto = "\n".join(texto_completo)
    finally:
        doc.close()

    for linea in texto.splitlines():
        if "PROTOCOLO" in linea.upper():
            match = PATRON_PROTOCOLO.search(linea.upper())
            if match:
                return match.group(1).strip()

    match_global = PATRON_PROTOCOLO.search(texto.upper())
    if match_global:
        return match_global.group(1).strip()

    raise ValueError(f"No se encontró el N° PROTOCOLO dentro de '{ruta_pdf.name}'.")


def obtener_nombre_base_final(carpeta: Path, pdf_referencia: Path | None = None) -> str:
    """Usa el nombre de la subcarpeta con sufijo _0; si es genérica, recurre al PDF."""
    nombre_carpeta = carpeta.name.strip()
    if nombre_carpeta and nombre_carpeta.upper() not in {"AUTOMATIZAR", "TOPOS"}:
        base_limpio = re.sub(r"_0$", "", nombre_carpeta, flags=re.IGNORECASE)
        return f"{base_limpio}_0"

    if pdf_referencia and pdf_referencia.exists():
        protocolo = extraer_protocolo_desde_pdf(pdf_referencia)
        base_limpio = re.sub(r"_0$", "", protocolo, flags=re.IGNORECASE)
        return f"{base_limpio}_0"

    raise ValueError(f"No se pudo determinar el nombre base para '{carpeta}'.")


def fusionar_pdfs(pdf_principal: Path, pdfs_adjuntos: list[Path], salida_temporal: Path) -> None:
    """Fusiona el PDF principal con los PDFs adjuntos en un solo PDF."""
    writer = PdfWriter()
    writer.append(str(pdf_principal))
    for adj in pdfs_adjuntos:
        if adj.resolve() != pdf_principal.resolve():
            writer.append(str(adj))
    with open(salida_temporal, "wb") as f_out:
        writer.write(f_out)


def es_archivo_ignorado(ruta: Path, ruta_script: Path) -> bool:
    return (
        ruta.resolve() == ruta_script
        or ruta.name in ARCHIVOS_EXCLUIDOS
        or ruta.name.startswith("~$")
        or ruta.name.startswith("__TMP_")
    )


def procesar_subcarpeta(subcarpeta: Path, ruta_script: Path) -> None:
    """Ejecuta fusión de PDFs, compresión del resto y limpieza dentro de una subcarpeta."""
    if not subcarpeta.exists() or not subcarpeta.is_dir():
        return

    archivos_iniciales = [
        p for p in subcarpeta.iterdir()
        if p.is_file() and not es_archivo_ignorado(p, ruta_script)
    ]
    if not archivos_iniciales:
        return

    for p in archivos_iniciales:
        esperar_archivo_libre(p)

    nombre_base_final = obtener_nombre_base_final(subcarpeta)
    ruta_pdf_final = subcarpeta / f"{nombre_base_final}.pdf"
    ruta_zip_final = subcarpeta / f"{nombre_base_final}.zip"

    # Paso 1: Fusionar PDFs PT + adjuntos
    pt_pdfs = sorted(
        [
            p for p in archivos_iniciales
            if p.name.upper().startswith("PT")
            and p.suffix.lower() == ".pdf"
            and p.resolve() != ruta_pdf_final.resolve()
        ],
        key=lambda x: x.name.lower(),
    )

    pdfs_ya_fusionados: set[Path] = set()

    if pt_pdfs:
        principales_numerados = [p for p in pt_pdfs if re.match(r"^PT\s*\d+", p.name.strip(), re.IGNORECASE)]
        pdf_principal = principales_numerados[0] if principales_numerados else pt_pdfs[0]

        otros_pt_pdfs = [p for p in pt_pdfs if p != pdf_principal]
        demas_pdfs = sorted(
            [
                p for p in archivos_iniciales
                if p.suffix.lower() == ".pdf"
                and p != pdf_principal
                and p not in otros_pt_pdfs
                and p.resolve() != ruta_pdf_final.resolve()
            ],
            key=lambda x: x.name.lower(),
        )
        pdfs_adjuntos = otros_pt_pdfs + demas_pdfs

        pdf_fusionado_tmp = subcarpeta / "__TMP_PROTOCOLO_FUSIONADO__.pdf"
        fusionar_pdfs(pdf_principal, pdfs_adjuntos, pdf_fusionado_tmp)

        if ruta_pdf_final.exists():
            ruta_pdf_final.unlink()
        shutil.move(str(pdf_fusionado_tmp), str(ruta_pdf_final))

        pdfs_ya_fusionados = {pdf_principal.resolve()} | {p.resolve() for p in pdfs_adjuntos}
        print(f"[{subcarpeta.name}] PDF fusionado: '{ruta_pdf_final.name}'")
    elif ruta_pdf_final.exists():
        print(f"[{subcarpeta.name}] PDF ya existente: '{ruta_pdf_final.name}'")
    else:
        print(f"[{subcarpeta.name}] Sin PDFs 'PT' ni '{ruta_pdf_final.name}'. Se omite.")
        return

    # Paso 2: Comprimir archivos restantes en <SUBCARPETA>_0.zip
    archivos_para_zip = [
        p for p in subcarpeta.iterdir()
        if p.is_file()
        and not es_archivo_ignorado(p, ruta_script)
        and p.resolve() not in pdfs_ya_fusionados
        and p.resolve() != ruta_pdf_final.resolve()
        and p.resolve() != ruta_zip_final.resolve()
    ]

    if archivos_para_zip:
        zip_tmp = subcarpeta / f"__{nombre_base_final}__.zip"
        with zipfile.ZipFile(zip_tmp, "w", compression=zipfile.ZIP_DEFLATED) as zf:
            for item in archivos_para_zip:
                zf.write(item, arcname=item.name)

        if ruta_zip_final.exists():
            ruta_zip_final.unlink()
        shutil.move(str(zip_tmp), str(ruta_zip_final))
        print(f"[{subcarpeta.name}] Resto comprimido en: '{ruta_zip_final.name}'")

    # Paso 3: Eliminar originales sueltos ya fusionados o comprimidos
    for item in [p for p in pdfs_ya_fusionados] + archivos_para_zip:
        try:
            item.unlink()
        except Exception as exc:
            print(f"[{subcarpeta.name}] [AVISO] No se pudo eliminar '{item.name}': {exc}")


def procesar_ruta(ruta_objetivo: Path) -> None:
    """Procesa todas las subcarpetas de una carpeta raíz (ej. TOPOS) o una subcarpeta directa."""
    if not ruta_objetivo.exists():
        print(f"[ERROR] La ruta no existe: {ruta_objetivo}")
        return

    ruta_script = Path(__file__).resolve()
    subcarpetas = sorted([d for d in ruta_objetivo.iterdir() if d.is_dir()], key=lambda x: x.name.lower())

    if subcarpetas:
        for sub in subcarpetas:
            procesar_subcarpeta(sub, ruta_script)
    else:
        procesar_subcarpeta(ruta_objetivo, ruta_script)


def vigilar_ruta(ruta_objetivo: Path) -> None:
    from watchdog.events import FileSystemEventHandler
    from watchdog.observers import Observer

    ruta_script = Path(__file__).resolve()

    class Manejador(FileSystemEventHandler):
        def __init__(self) -> None:
            self._ultimo_disparo: dict[Path, float] = {}

        def _resolver_subcarpeta(self, ruta_str: str) -> Path:
            p = Path(ruta_str)
            try:
                rel = p.resolve().relative_to(ruta_objetivo.resolve())
                if len(rel.parts) >= 1 and (ruta_objetivo / rel.parts[0]).is_dir():
                    return ruta_objetivo / rel.parts[0]
            except ValueError:
                pass
            return p.parent if p.is_file() else p

        def _programar(self, path_str: str) -> None:
            ruta_evento = Path(path_str)
            if es_archivo_ignorado(ruta_evento, ruta_script):
                return

            sub_objetivo = self._resolver_subcarpeta(path_str)
            ahora = time.time()
            if ahora - self._ultimo_disparo.get(sub_objetivo, 0.0) < 1.5:
                return
            self._ultimo_disparo[sub_objetivo] = ahora

            time.sleep(1.2)
            try:
                procesar_subcarpeta(sub_objetivo, ruta_script)
            except Exception as exc:
                print(f"[ERROR] {exc}")

        def on_created(self, event):
            if not event.is_directory:
                self._programar(event.src_path)

        def on_moved(self, event):
            if not event.is_directory:
                self._programar(event.dest_path)

    observer = Observer()
    observer.schedule(Manejador(), str(ruta_objetivo), recursive=True)
    observer.start()
    print(f"[VIGILANDO] {ruta_objetivo} y sus subcarpetas (Ctrl+C para detener)")
    try:
        while True:
            time.sleep(1)
    except KeyboardInterrupt:
        observer.stop()
    observer.join()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(
        description="Une PDFs PT + adjuntos, comprime el resto y limpia originales por subcarpeta."
    )
    parser.add_argument("--carpeta", default=CARPETA_RAIZ_DEFECTO, help="Carpeta raíz (ej. TOPOS) o subcarpeta")
    parser.add_argument("--watch", action="store_true", help="Vigila cambios en tiempo real")
    args = parser.parse_args()

    objetivo = Path(args.carpeta)
    if args.watch:
        procesar_ruta(objetivo)
        vigilar_ruta(objetivo)
    else:
        procesar_ruta(objetivo)