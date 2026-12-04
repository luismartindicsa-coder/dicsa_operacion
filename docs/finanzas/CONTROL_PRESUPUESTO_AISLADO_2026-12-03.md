# Control del presupuesto — Centro de pagos

## Límite de integración

Las consultas de Finanzas y Mayoreo son sólo de lectura. El único punto de
escritura del módulo es `finanzas_save_payment_control`. Guarda exclusivamente
`finanzas_payment_control_plans` y su historial inmutable
`finanzas_payment_control_history`. No ejecuta pagos ni modifica facturas,
convenios, bancos, caja, ventas o proyecciones de Dirección.

La acción antigua Pagar/Abonar del centro se sustituyó por Llevar al control:
prepara una referencia editable dentro de esta página, sin abrir la captura
bancaria con datos de ejecución.

## Uso

1. Cargar cierre diciembre o reporte 2027: ambos llegan como borradores, sin
   movimientos realizados. También puede crearse un presupuesto vacío.
2. Verificar saldos iniciales al corte y asignar el efectivo a bóveda/caja.
   Los importes históricos de efectivo no se asignan automáticamente a una caja.
3. Revisar partidas y fechas. Fijar base conserva el presupuesto para comparar
   ajustes posteriores; no confirma cobros ni concede autorizaciones externas.
4. Agenda: revisar cobros y pagos del día, semana, mes o periodo completo.
5. Apartados: consultar aportaciones del periodo y déficit acumulado por obligación.
   Apartar es una protección del saldo de control; no un egreso bancario.
6. Registrar pago/cobro aquí exige fecha real, importe y referencia. Puede ser
   parcial. Un pago consume su apartado una sola vez. No se permite registrar a
   futuro ni en una ubicación desconocida.
La corrección del último registro requiere motivo y conserva la versión anterior
en el historial. Nunca revierte una operación real.

7. Traspaso interno genera las dos contrapartidas atómicas sólo en este control,
   conservando el saldo total y excluyéndose de ingresos/gastos presupuestarios.
8. Resumen compara base, vigente y registros por fecha real; Rezago muestra
   saldo del calendario de abonos, no reemplaza el estado de cuenta del proveedor.
9. Historial identifica motivo, versión y usuario. Conflictos de versión rechazan
   el guardado; no se sobrescribe silenciosamente una edición de otro usuario.

No registrar aquí algo dos veces: una operación real de otra página se consulta
y se marca aquí una sola vez con su referencia. Consultar no sincroniza cambios.
Al sustituir cobros agregados del reporte por cuentas concretas, editar la meta
agregada correspondiente para no duplicar ingresos. La importación por ID impide
copiar dos veces la misma referencia, pero no identifica equivalencias semánticas.

## Datos y condiciones

- Fuentes: Presupuesto_DICSA_2027 v5, calendario/resguardos 03/12 y cierre diciembre
  v2. El paquete 2027 incluye vencimientos de enero 2028 para proteger cierre.
- Total pagos calendario 2027: $87,813,526.06. Redondeo acumulado de centavos
  compensado en la última partida del año para conservar total fuente.
- Ninguna plantilla trae operaciones ejecutadas ni saldos iniciales confirmados.
- Cobranza comercial = META; desembolsos esperados = CONDICIONAL.
- La simulación de metas sólo cambia la proyección, nunca el saldo para apartar.
- El refuerzo de $1.25M y $60mil semanales NO se incorpora como recibido.
- Reservas calculadas antes de enero siguen siendo necesidades, no apartados reales.
- Prorrateos del reporte requieren sustituirse por obligaciones concretas cuando
  estén disponibles. No representan vencimientos bancarios confirmados.
- Diciembre y 2027 son controles separados: al cambiar de periodo trasladar saldo
  y reservas verificadas, sin duplicar la provisión de tarjeta de enero.
- Las metas de ventas por material siguen en Dirección; aquí se controlan sus
  consecuencias de cobro y pago. No se añadió un nuevo motor comercial.

## Habilitación

Aplicar únicamente `20261203160000_payment_control_isolated.sql` tras verificar el
estado de migraciones del entorno. No lanzar un `db push` indiscriminado con
migraciones pendientes ajenas. Publicar la versión de app con los dos assets.
La consulta remota de migraciones no pudo completarse en esta sesión por fallo
DNS del pooler de Supabase. No se aplicó SQL remoto ni se publicó la aplicación.

La pantalla muestra error explícito si falta la migración o no hay permiso.
Los roles autorizados por servidor: admin, direccion, ops_manager, finanzas,
contabilidad y accounting, con perfil activo. No hay fallback que simule guardado.

## Validación

Pruebas del modelo: reservas, parcialidades, fechas, traspasos, cobros condicionados,
no doble conteo, conservación de totales de plantillas. Prueba HTTP: guardado por
una única llamada al RPC aislado. Pruebas de widget: registro interno, cancelación
sin escritura, corrección interna, errores de carga y tamaños 1440×1050 / 1000×760.
13 pruebas pasaron en la comprobación local. El SQL requiere validación integrada en el
entorno de despliegue antes de activarlo; no se ejecutó contra producción.
