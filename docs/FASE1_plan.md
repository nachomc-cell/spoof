# Fase 1: plan (pendiente de tu confirmación)

Etiquetas: [VERIFICADO], [DOC], [SUPOSICIÓN], con el mismo sentido que en el informe de la Fase 0.

## 1. Requisitos del Mac

Lo que he comprobado en este Mac:

| Elemento | Estado |
|---|---|
| macOS | **27.2.1** (build 26B131) [VERIFICADO con `sw_vers`] |
| Xcode | **No instalado**. Spotlight no encuentra `com.apple.dt.Xcode`; solo están las Command Line Tools (`/Library/Developer/CommandLineTools`) [VERIFICADO] |
| Xcode necesario | **Xcode 27 o posterior**, por el formato nuevo `StikDebug.xcodeproj/project.xcproj` (StikDebug `README.md:103`) [DOC] |
| Versión mínima de iOS del proyecto | `IPHONEOS_DEPLOYMENT_TARGET` 17.4 [VERIFICADO en `project.xcproj`]; tu iOS 27.2.1 cumple |
| Rust | No hace falta para compilar: el repo incluye `StikDebug/idevice/libidevice_ffi.a` ya compilado (57 MB) [VERIFICADO]. Es un binario de terceros. Opcionalmente, más adelante podemos recompilarlo desde el código de idevice con Rust para no fiarnos del binario |

Que Xcode 27 funcione en macOS 27.2.1 es una **[SUPOSICIÓN]**: confírmalo en la ficha de Xcode del Mac App Store, en "Compatibilidad".

### Cómo verificarlo tras instalar Xcode
1. Instala Xcode desde el Mac App Store.
2. Ábrelo una vez y acepta la licencia.
3. Ve a Xcode ▸ Ajustes… ▸ Ubicaciones ▸ Herramientas de línea de comandos y elige "Xcode 27.x".

Después, en Terminal:

```bash
xcodebuild -version
```

```bash
xcode-select -p
```

```bash
xcrun --sdk iphoneos --show-sdk-version
```

Resultado esperado:
- `Xcode 27.x`;
- la ruta `/Applications/Xcode.app/Contents/Developer`;
- un SDK de iOS 27.x.

### R2 (sin firma de Apple)
Se compila **sin firmar** desde la línea de comandos (`CODE_SIGNING_ALLOWED=NO`), se empaqueta un `.ipa` y lo firma SideStore en el iPhone. Ahora tienes AltStore, que necesita AltServer en el Mac para renovar la firma, así que no cumple R3. La Fase 1 incluye pasar a SideStore.

---

## 2. Buscar y la ubicación simulada: lo que se sabe

**Respuesta clara: no he encontrado ninguna forma documentada ni ningún mecanismo en el código para que Buscar use la ubicación simulada. Tampoco lo encuentro para la ubicación que ven las Personas.**

- El servicio que usa StikDebug (DVT `LocationSimulation`) solo tiene dos órdenes, `simulateLocationWithLatitude:longitude:` y `stopLocationSimulation` (`idevice/src/services/dvt/location_simulation.rs:75,93`) [VERIFICADO]. No hay ningún parámetro para elegir a qué procesos afecta. Ni idevice ni StikDebug mencionan Buscar (grep de `findmy|searchparty|fmip|fmf`: 0 resultados) [VERIFICADO].
- Los procesos de Buscar en iOS son de código cerrado. No hay código que leer, así que cualquier explicación es una hipótesis.
- Apple no lo documenta. En los foros de desarrolladores hay una pregunta exactamente sobre esto (si la simulación afecta a Personas o a Dispositivos), y en noviembre de 2026 sigue sin respuesta oficial.
- Tu prueba del punto 4 encaja con que Buscar obtiene la ubicación por otra vía: la simulación estaba viva en Mapas y en Tiempo mientras Buscar mostraba tu casa.

### Hipótesis para los saltos a casa (sin verificar)
- **H1.** El proceso de Buscar del sistema lee la ubicación por un camino al que no llega la simulación de desarrollador.
- **H2.** La **red de Buscar**: otros dispositivos Apple cercanos (incluido tu propio Mac en casa) detectan el Bluetooth del iPhone e informan de **su propia** ubicación real. Encaja con saltos "aleatorios" de unos minutos estando en casa.
- **H3.** Saltos cortos y reales en la simulación. Tu prueba de 15 min lo hace poco probable, pero el registro lo descartará del todo.

Si H1 es la causa, no hay solución sin jailbreak. Modificar los procesos del sistema queda fuera del alcance de este proyecto.

### Sobre Snapchat y WhatsApp
Son apps normales que leen la ubicación con CoreLocation, así que **probablemente** ven la simulación [SUPOSICIÓN; se prueba]. Pero iOS tiene una API pública, `CLLocationSourceInformation.isSimulatedBySoftware`, que les permite **detectar** que la ubicación es simulada. Apple confirma que se marca con la simulación de Xcode. Cualquier app puede comprobarlo y actuar en consecuencia; en Snapchat eso podría acabar en bloqueo de la cuenta según sus normas.

---

## 3. Plan de la Fase 1 (cada paso espera tu OK)

**P1. Preparación**
- Instalar Xcode 27 y verificarlo (sección 1).
- Instalar SideStore con iloader.
- Quitar StikDebug de AltStore, para respetar el límite de 3 apps.

**P2. Fork mínimo**
- Fork de `StephenDev0/StikDebug` con un bundle ID propio, compilado sin firmar.
- Script `build_ipa.sh` (archivo nuevo, completo) que genera el `.ipa`.
- Primera prueba: tu build hace lo mismo que la oficial (teletransporte con WiFi).

**P3. Registro de diagnóstico** (archivos nuevos `DiagnosticLog.swift` y `DiagnosticLogView.swift`)
- Formato: JSON Lines en `Documents/diag/AAAA-MM-DD.jsonl`, una línea por evento, hora ISO-8601 con milisegundos y zona horaria.
- Eventos que se registran:
  - `send` en cada reenvío de 4 s, con lat/lon, resultado y código de error;
  - `net` en cada cambio de `NWPathMonitor` (wifi, cellular, status, ¿hay utun?);
  - `tunnel`, `dvt` y `ddi` en cada cambio de estado o error;
  - `app` en cada cambio de primer plano, segundo plano o pantalla bloqueada (protected data available/unavailable);
  - `audio` en cada interrupción;
  - `selfcheck` cada 30 s: lo que lee nuestra propia app por CoreLocation (lat/lon, precisión, `isSimulatedBySoftware`).
- Se exporta desde Ajustes ▸ Diagnóstico ▸ Exportar, con la hoja de compartir del sistema.
- Se enganchará al código existente con instrucciones de buscar y reemplazar en `IdeviceFFIBridge.swift` (`simulate_location`), `LocationSimulationSession.swift` (temporizador de 4 s) y `TunnelManager.swift`.

**P4. Flujo "elegir y luego conectar"** (vista y estado nuevos)
1. Con datos: eliges el punto en el mapa o con el buscador → se guarda como "pendiente".
2. La app te guía: "Activa el modo avión". Detecta con `NWPathMonitor` cuando no hay ni WiFi ni datos móviles.
3. En cuanto se cumple: túnel → DVT → envía la coordenada guardada → lo confirma en el registro.
4. "Ya puedes quitar el modo avión". Detecta que los datos vuelven y que los envíos siguen funcionando.
5. Opción de automatizarlo con un Atajo que active y desactive el modo avión, como hacen SideStore y RouteLocation con `shortcuts://run-shortcut`. iOS no tiene ninguna API pública para que una app cambie el modo avión por sí misma [SUPOSICIÓN fuerte]. Que Atajos tenga la acción de modo avión lo verificaré en tu iPhone antes de depender de ella.

**P5. Pruebas (a)–(e) y prueba de filtración** (sección 4).

No hay rutas, catálogos ni mapa sin conexión en esta fase.

---

## 4. Prueba de filtración: ¿se corta la simulación o Buscar usa otra vía?

Hace falta una sola fuente de tiempo: los dos dispositivos con la hora automática.

1. En el iPhone: activar la simulación en un punto lejano (París), bloquear la pantalla y dejar pasar 60 min.
2. En el Mac, en Buscar, cada vez que veas un salto a casa, anota la hora exacta y la marca de "Hace X min" que muestra Buscar. Lo ideal es una captura con la hora visible.
3. Exporta el registro y crúzalo con esas horas:
   - **En el momento del salto hay `send` con error, un hueco de más de 8 s o `selfcheck` con la ubicación real** → la simulación se cortó (H3). Hay que mejorar la reconexión.
   - **Los `send` son correctos y `selfcheck` dice París (simulado = true), pero Buscar muestra casa** → Buscar obtiene la ubicación real por su cuenta (H1/H2). No es un fallo de nuestra app.
4. Para separar H1 de H2, repite la prueba con el iPhone **lejos de tus otros dispositivos Apple** (por ejemplo, el Mac apagado y sin iPad ni Watch cerca). Si los saltos desaparecen o cambian, apunta a la red de Buscar (H2).
5. **Pestaña Personas**:
   - Comprueba en Ajustes ▸ [tu nombre] ▸ Buscar que "Usar este iPhone como Mi ubicación" está activado. Si no, las Personas ven la ubicación de otro dispositivo.
   - Pide a alguien que te sigue que haga capturas con la hora mientras repites el paso 1.
6. Snapchat y WhatsApp: comparte la ubicación en tiempo real con una cuenta de prueba tuya, en las mismas ventanas de tiempo.
