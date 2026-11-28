# Fase 2: movimiento A → B con velocidades realistas

Análisis previo a la implementación. **No se ha tocado código.** Pendiente de tu OK.

Etiquetas: [VERIFICADO] lo he leído en el código o en el SDK; [SUPOSICIÓN] valor o comportamiento sin comprobar.

---

## 1. Qué hay hoy en Spoof

Todo está en `StikDebug/Views/MapSelectionView.swift`, heredado de StikDebug:

| Pieza | Dónde | Qué hace |
|---|---|---|
| Cálculo de ruta | `refreshRoute()` (línea 1568) | `MKDirections` con `transportType = .automobile` fijo [VERIFICADO] |
| Remuestreo | `sampledRouteCoordinates` (línea 103), cada 10 m | Un punto cada 10 m (`pathSamplingDistance`, línea 44) |
| Velocidad por tramo | `buildPlaybackSamples` (línea 306) | Límite `maxspeed` de OpenStreetMap del tramo más cercano; si no hay, velocidad media de Apple (`distance / expectedTravelTime`) o 13,4 m/s en rutas importadas |
| Reproducción | `startRoutePlayback` (línea 1663) | Recorre las muestras con `Task.sleep(delayFromPrevious)` y envía cada punto |
| Tick nominal | `playbackTickInterval = 0.5` (línea 45) | Medio segundo entre puntos |

### Limitaciones

1. **Solo coche.** No hay andar, bici ni bus.
2. **Velocidad a escalones.** Cada tramo de 10 m tiene su velocidad fija: pasa de 0 a 50 km/h en el primer punto y frena de golpe al llegar.
3. **Sin curvas.** Una rotonda se toma a la velocidad máxima de la vía.
4. **Reloj que deriva.** Cada `Task.sleep` se suma al tiempo que tarda el envío (unos 20–100 ms). En una ruta de 1 h el retraso se acumula y la velocidad real queda por debajo de la calculada.
5. **Ticks irregulares.** El intervalo depende de la longitud del tramo; no hay una frecuencia fija.
6. **Si falla un envío, la ruta se para** y la app se queda en el último punto. La reconexión es el punto 3 de la Fase 2 y va aparte.

Lo que se conserva: el cálculo con MapKit, la descarga de límites de OpenStreetMap (`OpenStreetMapSpeedLimitService`, líneas ~60–300), la interfaz de origen y destino, y el reenvío cada 4 s al terminar.

---

## 2. Arquitectura propuesta

Separar el movimiento de la vista, en una carpeta nueva `StikDebug/Services/Motion/`:

| Archivo nuevo | Responsabilidad |
|---|---|
| `TransportProfile.swift` | Los perfiles (andar, bici, coche, bus, personalizado) con sus parámetros |
| `SpeedPlanner.swift` | Recibe la geometría de la ruta y los límites y devuelve la **velocidad en cada metro** (límite de vía, curvas, aceleración y frenado, paradas) |
| `MotionPlan.swift` | Integra esa velocidad en el tiempo: dado *t* segundos desde la salida, devuelve posición, velocidad y rumbo. Duración total = ETA |
| `RoutePlayer.swift` | Reloj a **1 Hz**: en cada tick calcula la posición para la hora actual y la envía. Pausa, reanudar y fin |

Cambios en `MapSelectionView.swift`:
- `refreshRoute()` usa el `transportType` del perfil.
- `buildPlaybackSamples` y `startRoutePlayback` pasan a usar `SpeedPlanner`, `MotionPlan` y `RoutePlayer`. El código antiguo se elimina.
- La hoja de ruta añade un selector de modo y la velocidad personalizada.
- Durante la reproducción se muestran la velocidad actual, la distancia restante y el botón de pausa.

Las piezas de `Motion/` son cálculo puro (Foundation y CoreLocation). Se pueden comprobar en el Mac con un script `tools/test_motion.swift` sin instalar nada en el iPhone; el proyecto no tiene target de tests porque upstream lo quitó.

---

## 3. Perfiles de velocidad

| | Andar | Bici | Coche | Bus | Personalizado |
|---|---|---|---|---|---|
| Ruta de MapKit | `.walking` | `.cycling` (si no hay ruta, `.walking`) | `.automobile` | `.automobile` | La del modo base que elijas |
| Velocidad de crucero | 1,4 m/s (5 km/h) | 4,5 m/s (16 km/h) | Límite de la vía × 0,95 | Límite de la vía × 0,85 | La que pongas (1–300 km/h) |
| Tope | 1,8 m/s (6,5 km/h) | 7 m/s (25 km/h) | 33 m/s (120 km/h) | 22 m/s (80 km/h); en ciudad 14 m/s (50 km/h) | La misma velocidad |
| Sin dato de límite | — | — | Media de Apple para esa ruta | Media de Apple × 0,8 | — |
| Aceleración | 0,5 m/s² | 0,8 m/s² | 2,0 m/s² | 1,0 m/s² | La del modo base |
| Frenado | 0,7 m/s² | 1,5 m/s² | 3,0 m/s² | 1,3 m/s² | La del modo base |
| Aceleración lateral en curva | — (no limita) | 2,0 m/s² | 3,0 m/s² | 1,5 m/s² | La del modo base |
| Velocidad mínima en curva | — | 2,5 m/s (9 km/h) | 4 m/s (15 km/h) | 3 m/s (11 km/h) | La del modo base |
| Variación natural | ±8 % | ±6 % | ±3 % | ±3 % | Desactivada |
| Paradas | — | — | — | Opcional: cada ~400 m, 20 s | — |

Notas:
- Los valores son típicos de la literatura de movilidad y de confort de vehículos (unos 0,2–0,3 g laterales en coche) [SUPOSICIÓN: no los he medido; se ajustan tras probarlos].
- **`.cycling` existe en el SDK** (`MKDirectionsTypes.h`: `MKDirectionsTransportTypeCycling`, iOS 14+) [VERIFICADO]. Que Apple devuelva rutas en bici en tu zona está sin verificar; si no hay ruta, se usa `.walking`.
- **Bus:** MapKit solo da tiempos estimados para transporte público, no rutas (`MKDirectionsTransportTypeTransit … // Only supported for ETA calculations`) [VERIFICADO]. Por eso el bus usa la ruta en coche con la dinámica y las paradas de un autobús. No sigue líneas reales.
- **Límites de velocidad** (coche y bus): se reutiliza la descarga de OpenStreetMap que ya existe. Funciona con datos o WiFi; sin red se usa la media de Apple.
- **«Variación natural»:** una oscilación suave (no aleatoria tick a tick) de la velocidad de crucero, para que no parezca un metrónomo.
- **Avión** (punto 4 de la Fase 2): sería un perfil aparte, con línea recta por círculo máximo, ~250 m/s y rampas de despegue y aterrizaje. Lo dejo para después de este paso.

---

## 4. Cómo se calcula la velocidad en cada punto

### 4.1 Geometría
La ruta se remuestrea **cada 5 m**. Ahora son 10 m; a 5 km/h serían 7 s entre puntos, y con 5 m las curvas se ven mejor. Cada punto *i* tiene su distancia acumulada *sᵢ* desde la salida.

### 4.2 Velocidad máxima permitida en cada punto
```
vmax[i] = min( crucero_del_perfil,
               tope_del_perfil,
               límite_de_vía[i] × factor,      (coche y bus)
               v_curva[i] )
```

### 4.3 Reducción en curvas
1. Para cada punto se toman el punto ~15 m antes y el ~15 m después, y también a ~7,5 m; se usa el menor radio (la ventana corta capta los giros de cruce).
2. El **radio de curvatura** *R* es el de la circunferencia que pasa por esos tres puntos:
   `R = (a · b · c) / (4 · área del triángulo)`. En línea recta, *R* → ∞.
3. Velocidad máxima en curva: **`v_curva = √(a_lat · R)`**, acotada entre la mínima en curva del perfil y la de crucero.
4. Se toma el **mínimo en una ventana de ±10 m**, para que la reducción cubra la curva entera y no un único punto.

Ejemplos con coche (a_lat = 3 m/s²):

| Situación | R | v_curva |
|---|---|---|
| Giro de 90° en un cruce | ~10 m | 5,5 m/s (20 km/h) |
| Rotonda pequeña | ~15 m | 6,7 m/s (24 km/h) |
| Curva de carretera | ~50 m | 12,2 m/s (44 km/h) |
| Curva amplia | ~200 m | 24,5 m/s (88 km/h) |

### 4.4 Aceleración y frenado (dos pasadas)
Es el método clásico de perfil de velocidad con límites de aceleración:

1. **Pasada hacia delante (acelerar):** `v[0] = 0` y, para cada punto,
   `v[i+1] = min( vmax[i+1], √(v[i]² + 2 · acel · Δs) )`.
2. **Pasada hacia atrás (frenar):** `v[final] = 0` y, de atrás hacia delante,
   `v[i] = min( v[i], √(v[i+1]² + 2 · frenado · Δs) )`.

Resultado: sale desde parado, acelera hasta la velocidad de crucero, **empieza a frenar antes** de cada curva, recupera al salir y llega parado al destino.

Ejemplo de coche: de 0 a 50 km/h necesita ~48 m y ~7 s; para frenar de 50 a 20 km/h antes de un cruce necesita ~27 m.

### 4.5 Paradas (bus)
Si se activan, cada ~400 m se fija `vmax = 0` en ese punto. Las dos pasadas generan solas la frenada y la arrancada, y se añade el tiempo de parada (20 s) en la tabla de tiempos.

### 4.6 De velocidad a tiempo
Con *v(s)* se integra el tiempo de cada tramo (≈5 m): el cambio de velocidad se hace con la aceleración o el frenado del perfil y el resto del tramo va a velocidad constante (acelerar al principio del tramo, frenar al final), más las paradas. Así el tiempo es exacto también a velocidades muy bajas. Así se obtiene la tabla *s → t*, la **duración total (ETA propia)** y la función inversa *t → s* para el reproductor.

---

## 5. Ticks a 1 Hz

**Reproducción basada en el reloj**, no en la suma de esperas:

1. Al empezar se guarda `inicio = ahora`.
2. Cada tick se programa para `inicio + n segundos` exactos, con un `Timer` en el RunLoop principal en modo `.common`. Es el mismo mecanismo que el reenvío de 4 s, que ya funciona con la pantalla bloqueada.
3. En cada tick:
   - `t = ahora − inicio − tiempo_en_pausa`;
   - `s = s(t)` por búsqueda binaria en la tabla, y se interpola la coordenada;
   - se envía con `simulate_location` (cola `LocationSimulationCommandQueue`).
4. Si un tick llega tarde o un envío tarda, el siguiente **se pone al día solo**: la posición siempre corresponde a la hora real y el retraso no se acumula.
5. **Pausa:** congela *t*. **Reanudar:** sigue desde el mismo punto.
6. **Al terminar:** se queda en el destino con el reenvío de 4 s que ya existe.
7. **Si falla un envío:** en este paso se mantiene el comportamiento actual (parar). En el punto 3 de la Fase 2, el reloj seguirá corriendo y, al reconectar, la posición saltará a donde «debería» estar.

### Limitación del servicio DVT
`location_simulation_set` solo recibe latitud y longitud (`simulateLocationWithLatitude:longitude:` en `idevice/src/services/dvt/location_simulation.rs:93`) [VERIFICADO]. **No se pueden enviar velocidad ni rumbo.** Supongo que iOS los deduce de los puntos sucesivos o los deja como desconocidos [SUPOSICIÓN]. Lo comprobaremos con el selfcheck, añadiendo `speed` y `course` a ese evento.

### Ruido GPS (opcional)
Un desplazamiento de 2–4 m que cambia despacio, para que la traza no sea una línea perfecta. Propongo dejarlo desactivado por defecto y activarlo en Ajustes.

---

## 6. Interfaz

En la hoja «Simular ruta»:
- Selector **Andar · Bici · Coche · Bus · Personalizado**.
- En Personalizado: velocidad en km/h y modo base de la ruta (a pie, bici o coche).
- En Bus: interruptor «Paradas».
- Resumen antes de empezar: distancia, **duración calculada por Spoof** y velocidad media.

Durante la reproducción, en el panel inferior:
- velocidad actual, distancia y tiempo restantes;
- **Pausa / Reanudar** y **Detener**;
- multiplicador ×1 / ×2 / ×5, para pruebas.

---

## 7. Registro de diagnóstico

Eventos nuevos:
- `route_start`: modo, distancia, duración y número de puntos.
- `route_tick`: **1 de cada 10 ticks**, para no llenar el registro, con *s*, *v* y el retraso del tick respecto al reloj.
- `route_pause` / `route_resume` / `route_end`.

El analizador incluirá la duración real frente a la prevista y el retraso máximo de tick.

---

## 8. Plan de implementación (cada paso espera tu OK)

1. **Núcleo de movimiento:** `TransportProfile`, `SpeedPlanner` y `MotionPlan`, más `tools/test_motion.swift`, que imprime la ETA y el perfil de velocidad de rutas de prueba (recta, cruce de 90°, rotonda). Sin cambios en la app.
2. **Reproductor a 1 Hz:** `RoutePlayer`, sustituyendo `startRoutePlayback`, con los eventos de registro. Se prueba con el modo Coche.
3. **Interfaz:** selector de modo, Personalizado, paradas de bus, panel de reproducción con pausa y multiplicador.
4. **Ajuste fino** con tus pruebas reales (valores de la tabla 3).
5. Después: perfil **avión** (punto 4 de la Fase 2) y **reconexión automática** (punto 3).

Cada paso termina con compilación, commit, release en `spoof-dist` y push.

---

## 9. Decisiones que necesito

1. ¿Te valen los valores de la tabla 3 como punto de partida?
2. Bus: ¿paradas activadas por defecto o desactivadas?
3. Ruido GPS: ¿desactivado por defecto?
4. Personalizado: ¿rango de 1 a 300 km/h?
5. ¿Incluyo el multiplicador ×2 / ×5 o solo ×1?
