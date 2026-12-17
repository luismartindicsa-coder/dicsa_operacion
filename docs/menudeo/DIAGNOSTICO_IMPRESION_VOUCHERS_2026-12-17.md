# Retraso en Guardar e imprimir: Depósitos y gastos

Fecha: 17 de diciembre de 2026.

Estado: corrección local en código y verificación automatizada. No se ha instalado
una nueva versión en la computadora de Menudeo ni verificado la salida física de
su impresora de Windows.

## Causa reproducida

El usuario confirmó que la espera ocurre en **Guardar e imprimir**, en Windows.
Después de confirmar el guardado, `onPersistRecord` esperaba a `_loadVouchers()`
antes de devolver el registro al diálogo. Solo entonces comenzaba el PDF.

Esa recarga descarga todo el historial por páginas de 1,000 vouchers, consulta
los comprobantes pendientes y obtiene todos los renglones en grupos de 80 IDs,
uno después de otro. El tiempo para imprimir un solo movimiento dependía así
del tamaño del historial y de la latencia de múltiples consultas innecesarias
para construir ese ticket.

Se reprodujo con la pantalla real y un servidor simulado: se confirmó el guardado
y se mantuvo pendiente la respuesta de la recarga. Con el código anterior, el
visor no recibía el PDF durante los 3 segundos de observación; solo lo recibía
al liberar la recarga. No se crearon ni modificaron registros reales.

## Recorrido y responsabilidades

| Etapa | Comportamiento comprobado |
| --- | --- |
| Pulsar Guardar e imprimir | Valida el formulario y espera la confirmación de `men_create_cash_voucher`, incluido el folio definitivo. |
| Historial | Antes bloqueaba la generación; ahora se actualiza por separado y conserva inmediatamente el registro confirmado en pantalla. |
| Generación | PDF local con `package:pdf`, logo incluido en la app y fuentes incorporadas al generador. No hay HTML, conversión remota ni descarga de fuentes. |
| Archivo | Una página de 78 × 133 mm; escritura en archivo temporal antes de abrirlo. |
| Windows | Ejecuta `cmd /c start "" <archivo.pdf>` para abrir el visor asociado. El módulo no envía un comando directo de impresión. |
| Impresora y cola | El visor, el controlador y el servicio de impresión de Windows gestionan el envío posterior. No se pudo inspeccionar ese equipo desde esta sesión en macOS. |

La ruta compartida `MenudeoTicketPrinter`, que envía dos copias mediante
PowerShell para otros tickets de Menudeo, **no participa** en Depósitos y gastos.
No se modificó.

## Corrección

- Se usa inmediatamente el registro y el folio confirmados para generar el PDF.
- La recarga del historial es silenciosa y no se espera antes de imprimir.
- Una respuesta antigua no puede sustituir una actualización más reciente.
- Si falla la recarga, se conserva el voucher confirmado en la lista.
- Un fallo del visor indica que el voucher sí quedó guardado; se puede reintentar
  la impresión sin repetir el guardado.
- El aviso de éxito dice que se abrió el PDF para imprimir. No asegura que la
  impresora ya haya recibido o producido el ticket.

Se conservaron el diseño del PDF, las consultas de persistencia, importes,
folios, controles de duplicados y reglas financieras. No se modificaron otros
módulos ni se ejecutaron migraciones o escrituras contra la base real.

## Verificación

La prueba `menudeo_voucher_printing_test.dart` comprueba:

1. Depósito y gasto abren el PDF aun con la recarga detenida.
2. Se imprime con el folio devuelto por el servidor, no con el sugerido.
3. Reimprimir no produce consultas ni escrituras financieras adicionales.
4. Una recarga fallida conserva el registro confirmado.
5. Un fallo del visor permite reintentar sin volver a guardar.
6. Un guardado rechazado no abre ningún PDF.
7. Respuestas o errores antiguos no eliminan vouchers guardados posteriormente.
8. Un segundo clic durante la apertura no duplica la solicitud.

En una ejecución local aislada, el tiempo desde el clic hasta tener el archivo
listo y llamar al abridor fue de **80 ms para depósito y 16 ms para gasto**, con
la recarga pendiente. Son medidas con servidor y visor simulados, no tiempos de
la computadora ni de la impresora de Menudeo.

Se generaron PDFs con datos ficticios marcados `PRUEBA SIN VALOR`, se comprobaron
su página y dimensiones, se extrajo su texto y se revisaron visualmente ambos
documentos renderizados: folio 1017, concepto, persona, importe $1,234.50,
descripción y firmas correctos. El generador y su distribución no cambiaron.

Comandos de comprobación:

Resultado final: **33 pruebas de Menudeo aprobadas**, análisis estático sin
observaciones y revisión del diff sin errores de espacios.

```sh
flutter test --no-pub test/menudeo --reporter expanded
dart analyze lib/app/menudeo/menudeo_deposits_expenses_page.dart test/menudeo/menudeo_voucher_printing_test.dart
git diff --check
```

Para volver a producir los PDFs de prueba sin tocar la base real:

```sh
DICSA_PRINT_QA_DIR=/tmp/dicsa_voucher_print_qa flutter test --no-pub test/menudeo/menudeo_voucher_printing_test.dart
```

## Validación pendiente en Windows

Una vez instalada una versión que incluya la corrección:

1. Abrir un voucher existente y pulsar Imprimir voucher, sin guardar cambios.
   Comprobar folio, importe, concepto y firmas en el visor.
2. Imprimirlo desde el visor en la impresora habitual. Revisar que aparezca una
   sola solicitud en la cola y que el papel salga completo, a la escala habitual.
3. En el siguiente movimiento legítimo que capture el operador, medir por
   separado: clic → PDF visible, envío desde el visor → trabajo en cola y
   trabajo en cola → salida del papel. No crear movimientos de prueba financieros.
4. Si el PDF abre rápido pero el papel sigue tardando, inspeccionar el estado de
   esa impresora, su conexión, controlador y trabajos pendientes en Windows.
   Ese tramo no fue medido ni corregido desde esta sesión.

No se modificaron preferencias de impresoras ni se cancelaron trabajos de cola.
