# P5: guion de pruebas en el iPhone

Versión de Spoof: 3.2.6 o posterior. Cada prueba deja rastro en el registro de diagnóstico; al final se analiza en el Mac con `tools/analizar_log.py`.

## Antes de empezar

1. **Hora:** iPhone y Mac con la hora automática (Ajustes ▸ General ▸ Fecha y hora ▸ Ajustar automáticamente). El analizador compara horas exactas.
2. **Registro limpio:** Spoof ▸ Ajustes ▸ Diagnóstico ▸ Borrar registros.
3. **LocalDevVPN conectado** durante todas las pruebas.
4. **Punto de prueba:** uno lejano y fácil de reconocer, por ejemplo París (48.8584, 2.2945).
5. **Hoja de notas:** para cada prueba apunta la hora de inicio y de fin, y en la prueba de filtración la hora de **cada salto** que veas en Buscar.

Cómo saber si la simulación está viva: Mapas y Tiempo en el iPhone muestran París. Cómo saber si hay un salto: Buscar en el Mac (Dispositivos ▸ tu iPhone) muestra tu casa.

---

## Escenarios de red (a)–(e)

Para cada uno: simula París, comprueba Mapas, deja la app **10 min en segundo plano con la pantalla bloqueada**, desbloquea y vuelve a comprobar Mapas y Tiempo. Apunta inicio, fin y resultado.

| | Red al empezar | Cómo conectar | Esperado |
|---|---|---|---|
| **(a)** | WiFi con internet | Tocar Simular | Conecta directo |
| **(b)** | WiFi activado sin internet (por ejemplo, el WiFi de un router sin conexión) | Tocar Simular | Conecta directo (el túnel es local) |
| **(c)** | Modo avión + WiFi activado | Tocar Simular | Conecta directo |
| **(d)** | Solo datos móviles | Tocar Simular → aparece «Activa el modo avión» → activarlo → esperar «Ya puedes desactivar» → desactivarlo | Conecta en modo avión y sigue con datos |
| **(d2)** | Igual que (d), con Ajustes ▸ Modo avión automático ▸ Usar Atajos | Tocar Simular y no tocar nada más | Los Atajos activan y desactivan el modo avión solos |
| **(e)** | Solo datos móviles, **sin** activar el modo avión | Tocar Simular y no activar el modo avión | A los 90 s el aviso cambia a «No se detectó el modo avión»: sin el truco no conecta |

Para (d2), crea antes en la app **Atajos** dos atajos:
- `ModoAvionOn`: acción de modo avión ▸ **Activar**.
- `ModoAvionOff`: acción de modo avión ▸ **Desactivar**.

La primera vez, iOS pedirá permiso para abrir Atajos y para volver a Spoof: acepta los dos.

Análisis de cada escenario en el Mac (con las horas apuntadas):

```bash
python3 ~/spoof/tools/analizar_log.py ~/Downloads/2026-11-29.jsonl --desde 10:00 --hasta 10:15
```

Lo importante del resumen: `ENVÍOS` sin fallidos, `CORTES ninguno`, `SELFCHECK` con 0 discrepancias y, en (d)/(d2), la línea `FLUJO AVIÓN` con `begin → connecting → connected → network_back`.

---

## Duración

Una prueba larga con solo datos móviles (escenario d o d2):

1. Simula París y bloquea el iPhone **2 horas** (puede estar en el bolsillo, moviéndote).
2. Al volver, comprueba Mapas y Tiempo y exporta el registro.
3. En el resumen mira `CORTES`, `SESIONES DVT` (más de 1 = hubo reconexiones) y la antigüedad máxima de los `tick`.

---

## Prueba de filtración (Buscar)

Objetivo: saber si los saltos a casa en Buscar son **cortes de Spoof** o **Buscar obteniendo la ubicación real por otra vía**.

1. Simula París con solo datos (escenario d) y bloquea el iPhone **60 min**.
2. En el Mac, abre Buscar ▸ Dispositivos ▸ tu iPhone y déjalo a la vista.
3. Cada vez que salte a tu casa: apunta la hora exacta (o haz una captura con el reloj del Mac visible) y lo que diga Buscar («Ahora», «Hace 1 min»…).
4. Al terminar, exporta el registro y ejecuta:

```bash
python3 ~/spoof/tools/analizar_log.py ~/Downloads/2026-11-29.jsonl --saltos 10:41 10:55:30 11:02
```

Cada salto sale con un veredicto:

| Veredicto | Significado |
|---|---|
| `CORTE DE LA SIMULACIÓN` | Spoof falló o dejó de enviar: hay que mejorar la reconexión (Fase 2, punto 3) |
| `FUGA DETECTADA POR LA APP` | Incluso la propia app leyó la ubicación real: la simulación no cubrió ese momento |
| `SIMULACIÓN CORRECTA` | Spoof estaba bien: Buscar recibió la ubicación real por otra vía del sistema |
| `SIN SIMULACIÓN ACTIVA` / `SIN DATOS` | El salto cae fuera de la simulación o del registro |

### Variante: lejos de tus otros dispositivos Apple

Repite la prueba con el iPhone **lejos de tu Mac, iPad o Apple Watch** (por ejemplo, el Mac apagado o en otra casa). Si los saltos desaparecen o cambian, apunta a la **red de Buscar**: otros dispositivos Apple que detectan tu iPhone por Bluetooth e informan de su propia ubicación real.

### Variante: Personas

1. Comprueba en el iPhone: Ajustes ▸ [tu nombre] ▸ Buscar ▸ «Usar este iPhone como Mi ubicación» **activado**.
2. Pide a alguien que te sigue en Buscar ▸ Personas que haga capturas **con la hora visible** cada pocos minutos durante la prueba.
3. Pasa sus horas al analizador igual que antes.

---

## Qué enviarme

- El resumen que imprime el analizador para cada escenario y para la prueba de filtración. No hace falta el `.jsonl`: contiene tu ubicación real en algunos eventos.
- Tus notas: escenario, horas y lo que viste en Mapas, Tiempo y Buscar.
