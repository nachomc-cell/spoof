# Fase 0: investigación y decisión de arquitectura

Fecha: 2026-11-28. Clones superficiales (`--depth 1`) revisados:

| Repo | Commit | Licencia |
|---|---|---|
| StephenDev0/StikDebug | `63713ea` (2026-11-20) | AGPL-3.0 |
| jkcoxson/idevice | `c8fff6d` (2026-11-21) | MIT |
| peijungwu0302-Wu/StikDebug ("RouteLocation") | `a32fbf0` (2026-10-25) | AGPL-3.0 (hereda) |
| SideStore/SideStore | `4f3d18d` (2026-11-06) | AGPL-3.0 |

Leyenda: **[VERIFICADO]** = lo he leído en el código citado. **[DOC]** = lo dice la documentación o un texto del propio proyecto, pero no lo he probado. **[SUPOSICIÓN]** = deducción mía o conocimiento general que no he comprobado aquí.

---

## 1. Cómo funciona StikDebug (upstream)

### Túnel
- La IP de destino es `10.7.0.1`, el loopback que expone LocalDevVPN: `StikDebug/Device/DeviceConnectionContext.swift:11` **[VERIFICADO]**
- El túnel se crea con `tunnel_create_rppairing(addr, hostname, pairingFile, …, &adapter, &handshake)`: `StikDebug/Device/JITEnableContext.swift:424` y `startTunnel()` en la línea 452 **[VERIFICADO]**
- En idevice, la función FFI está en `ffi/src/tunnel_provider.rs:296` y hace "TCP directo → RPPairing (JSON) → túnel". Si la verificación falla, ejecuta un pair-setup completo y actualiza el archivo de emparejamiento: comentario en las líneas 280-293 **[VERIFICADO]**
- `TunnelManager.start()` monta la DDI automáticamente cuando el túnel conecta: `Services/TunnelManager.swift:120` y `:142-145` **[VERIFICADO]**

### DDI
- Se descarga del repo de terceros `doronz88/DeveloperDiskImage` (imagen Cryptex personalizada): `Services/DeveloperDiskImageService.swift:156-166` **[VERIFICADO]**
- Se monta con `image_mounter_mount_personalized_rsd` después de leer `UniqueChipID` por lockdownd: `Device/IdeviceFFIBridge.swift:341-390` **[VERIFICADO]**

### Simulación de ubicación
- `simulate_location()` en `Device/IdeviceFFIBridge.swift:837-928` abre **su propio túnel** con el nombre `"StikDebugLocation"` (línea 874), separado del túnel general. Después llama a `remote_server_connect_rsd` → `location_simulation_new` → `location_simulation_set` **[VERIFICADO]**
- En idevice, esto es el servicio DVT `com.apple.instruments.server.services.LocationSimulation` con el selector `simulateLocationWithLatitude:longitude:` (y `stopLocationSimulation` para borrar): `idevice/src/services/dvt/location_simulation.rs:66,75,93` **[VERIFICADO]**
- idevice también tiene el servicio antiguo de lockdown `com.apple.dt.simulatelocation` (`idevice/src/services/simulate_location.rs:10`), pero StikDebug no lo usa **[VERIFICADO]**
- Mientras está activa, la coordenada **se reenvía cada 4 s**: `Services/LocationSimulationSession.swift:28` **[VERIFICADO]**
- La simulación se mantiene viva en segundo plano con audio silencioso (`.playback` + `.mixWithOthers`, `Services/BackgroundAudioManager.swift:76`) y con CLLocationManager configurado con `allowsBackgroundLocationUpdates = true`, `pausesLocationUpdatesAutomatically = false` y precisión de 3 km (`Services/BackgroundLocationManager.swift:20-23`). `Info.plist` declara los modos `audio`, `location` y `fetch` **[VERIFICADO]**
- Upstream **ya trae rutas**: `startRoute(...)` en `LocationSimulationSession.swift:33` **[VERIFICADO]**

### Emparejamiento
- En **iOS/iPadOS 27 o posterior**, StikDebug genera el archivo de emparejamiento en el propio iPhone (Ajustes → Pair a Device). En versiones anteriores hace falta iloader en el ordenador: `PAIRING.md` "Method 1/2" **[DOC]**. En el código, `ConnectionDiagnostics.swift:63` comprueba `#available(iOS 27.0, *)` **[VERIFICADO]**
- Cambiar o restablecer el código del iPhone invalida el archivo de emparejamiento: `PAIRING.md` **[DOC]**
- Compilar el proyecto requiere Xcode 27 por el formato nuevo `.xcproj`: `README.md:103` **[DOC]**

---

## 2. El fork RouteLocation (revisión de seguridad y funciones)

- Es un derivado de StikDebug **solo de ubicación**, con la UI en chino tradicional e inglés: `README.en.md` **[DOC]**
- **Red saliente**: en el código Swift solo encontré URLs de GitHub (su `source.json`, sus releases) y la DDI de doronz88. No hay `URLSession` fuera de `DeveloperDiskImageService.swift`. No he visto backend propio ni telemetría **[VERIFICADO con grep; no es una auditoría línea a línea]**
- **Entitlements**: HealthKit, app-sandbox y files.user-selected.read-only (`StikDebug/StikDebug.entitlements`) **[VERIFICADO]**
- ⚠️ **Escribe muestras en Salud** ("Health Sync", pasos falsos): `Services/HealthStepSyncService.swift:280,322,373` (`store.save(sample)`) **[VERIFICADO]**. Recomiendo no reutilizarlo. Además, no he verificado que el entitlement de HealthKit funcione al firmar con un Apple ID gratuito **[SUPOSICIÓN: podría impedir que SideStore firme la app]**
- **Pre-calentamiento**: `Services/LocationSessionCoordinator.swift:161-227`. Solo pre-calienta con WiFi y LocalDevVPN; con datos móviles o sin conexión se lo salta (línea 192) **[VERIFICADO]**
- **Arranque asistido por datos móviles**: `Services/CellularAssistedBootstrapStateMachine.swift` (915 líneas) y `Services/ShortcutBootstrapService.swift` (562 líneas). La máquina de estados sigue este orden (líneas 6-20): **apagar datos (Atajo DataOff) → esperar a que se corten → túnel RPPairing → RSD → DVT → verificar la primera escritura de ubicación → encender datos (Atajo DataOn) → esperar** **[VERIFICADO]**
  - Llama a los Atajos con `shortcuts://run-shortcut?name=…&input=text&text=<txId>` y una URL de retorno: `ShortcutBootstrapService.swift:199-213` **[VERIFICADO]**
  - Sus propios autores dicen que la recuperación por datos móviles y la reproducción en segundo plano "still require physical-iPhone validation": `README.en.md`, sección Validation Status **[DOC]**
- Afirma que la DDI "es opcional" para la simulación **[DOC, sin verificar]**. Es dudoso porque el servicio DVT normalmente lo aporta la DDI **[SUPOSICIÓN]**. Lo comprobaré en la prueba de concepto.

---

## 3. R4 (datos móviles): qué hay en el código

- **StikDebug upstream ya usa el truco del modo avión.** Cuando detecta una conexión solo por datos móviles, su diagnóstico pide: "Keep LocalDevVPN connected. Enable Airplane Mode…" (`ConnectionDiagnostics.swift:75-76`). Al conectar sin WiFi y sin datos, muestra: *"Connected over Airplane Mode. You can now disable Airplane Mode if you wish, StikDebug will remain connected."* (`ConnectionDiagnostics.swift:172`) **[VERIFICADO el texto; que la sesión se mantenga al quitar el modo avión es una afirmación del autor: DOC]**
- **SideStore usa otro mecanismo.** No activa el modo avión: apaga solo los **datos móviles** con dos Atajos del usuario (`TurnOffData` y `TurnOnData`, `AppConstants.swift:173-176`, con 1 s de retardo por defecto). Envuelve solo la parte local (instalar perfiles por loopback) y vuelve a encender los datos para hablar con Apple: `Core/Shortcuts/CellularRefreshManager.swift:89-156` y `Core/Operations/PipelineOperations/RefreshAppOperation.swift:48-55` **[VERIFICADO]**
- **Conclusión R4: [SIN VERIFICAR EN DISPOSITIVO], pero con base sólida.** Hay tres implementaciones independientes de la misma idea: abrir el túnel sin que los datos móviles sean la ruta activa y volver después. Lo que sigue sin probar es que la sesión DVT **ya abierta** sobreviva:
  - (i) a que vuelvan los datos móviles;
  - (ii) a un cambio de celda o de WiFi a datos móviles;
  - (iii) horas con la pantalla bloqueada.
- **Causa del problema [SUPOSICIÓN]**: con los datos móviles como ruta principal, la conexión TCP hacia `10.7.0.1` a través de LocalDevVPN no llega al servicio RemotePairing. No lo he encontrado documentado en el código, solo inferido de los mensajes de diagnóstico.

### Experimento propuesto (Fase 1)
Para cada escenario (a)-(e) se registra en un log persistente dentro de la app, con marca de tiempo:
1. el estado de `NWPathMonitor` (wifi/cellular);
2. cada etapa: túnel → RSD → `remote_server` → `location_simulation_new` → primer `set`;
3. el resultado de cada reenvío de 4 s, y el primer fallo con su código.

Para comprobar que el cambio es a nivel sistema: Mapas muestra la coordenada y una segunda app (por ejemplo Tiempo) también.

Para medir la duración: app en primer plano, luego en segundo plano y después con la pantalla bloqueada. Hasta el primer fallo o un máximo de 2 h.

En el escenario (d) se prueban dos variantes, cada una 3 veces: **modo avión** (método de StikDebug) y **solo datos apagados** (método de SideStore/RouteLocation).

Además, antes de escribir código, **haría primero estas pruebas con las builds existentes de StikDebug y RouteLocation**. Es la forma más barata de saber si R4 es viable.

---

## 4. R3 (instalación y auto-renovación gratuitas)

- **Elección: SideStore** (AGPL, código abierto). Puede renovar desde el iPhone con un Apple ID gratuito. El intent "Refresh All Apps" está en `AltStore/Intents/App Intents/RefreshAllAppsWidgetIntent.swift` **[VERIFICADO que existe]**. Hay una operación de refresco en segundo plano: `Core/Operations/OperationStep.swift:94,106` **[VERIFICADO]**
- Para que la renovación sea automática: una **automatización personal de Atajos** (por ejemplo diaria) que ejecute "Refresh All Apps", con el "cellular refresh" activado cuando no haya WiFi **[DOC/SUPOSICIÓN sobre la configuración exacta; se valida en la Fase 1]**
- Límites de una cuenta gratuita **[SUPOSICIÓN: límites conocidos de Apple, no verificados en este código]**:
  - la firma caduca a los **7 días**;
  - máximo **3 apps activas** firmadas (SideStore + tu app = 2; LocalDevVPN viene de la App Store y no cuenta);
  - **10 App IDs por semana**.
- SideStore necesita un servidor de "anisette" (de terceros) para iniciar sesión con Apple **[SUPOSICIÓN: no lo he verificado en este clon]**
- Instalación inicial sin herramientas de firma de Apple: iloader en el Mac instala SideStore **[DOC: PAIRING.md enlaza iloader]**. Mi app se compila en Xcode **sin firmar** y se exporta como `.ipa`, y la firma SideStore **[SUPOSICIÓN: los pasos de exportación sin firma se detallan en la Fase 1]**
- Descartado: servicios de certificados de pago o "enterprise" filtrados.

---

## 5. Decisión: fork de StikDebug

**Recomendación: hacer fork de StikDebug upstream y portar a mano, tras revisarlas, solo algunas piezas de RouteLocation** (la máquina de estados para datos móviles y el motor de rutas, sin Health Sync).

Por qué:
1. Upstream ya resuelve lo difícil y lo mantiene activamente: túnel, montaje de la DDI, emparejamiento en el propio iPhone en iOS 27, diagnósticos y supervivencia en segundo plano. Una app nueva sobre idevice tendría que reimplementar unas 3.000 líneas solo de `Device/` y `Services/`.
2. RouteLocation tiene casi todo lo de la Fase 2, pero es de un tercero, tiene menos uso, depende de HealthKit y su propio README admite que no lo han validado en un dispositivo real. Mejor como referencia que como base.
3. Licencias:
   - Fork de StikDebug: AGPL-3.0. Para **uso personal sin distribuir, no hay obligaciones prácticas**. Si algún día lo compartes (IPA, fuente pública), debes publicar el código completo bajo AGPL-3.0, conservar los avisos de copyright e indicar los cambios.
   - RouteLocation también es AGPL, así que mezclar código de los dos es compatible.
   - idevice es MIT: solo exige conservar el aviso de copyright.

Una app nueva sobre idevice solo tendría sentido para no depender de la AGPL. Eso no afecta al uso personal.

---

## 6. Resumen por requisito

| Req. | Estado | Cómo | Fuente |
|---|---|---|---|
| R1 ubicación a nivel sistema | **Viable** (verificado en código) | DVT LocationSimulation vía túnel RPPairing + LocalDevVPN, reenvío cada 4 s | `IdeviceFFIBridge.swift:837-928`; `idevice/.../dvt/location_simulation.rs:66-93` |
| R2 100 % gratis | **Viable** | SideStore + Apple ID gratuito + LocalDevVPN (gratis en la App Store) + DDI de doronz88 | sección 4 |
| R3 renovación desde el iPhone | **Viable con límites** (7 días, 3 apps) | SideStore + automatización de Atajos "Refresh All Apps" | `RefreshAllAppsWidgetIntent.swift`; `CellularRefreshManager.swift` |
| R4 solo datos móviles | **Sin verificar** (el código existe en 3 proyectos) | Abrir el túnel con modo avión o datos apagados, y restaurar los datos | `ConnectionDiagnostics.swift:75,172`; `CellularAssistedBootstrapStateMachine.swift:6-20` |
| Emparejamiento sin Mac | **Solo en iOS 27+** | "Pair a Device" en el propio iPhone | `PAIRING.md`; `ConnectionDiagnostics.swift:63` |
| DDI tras reiniciar | **Viable desde el iPhone** | Montaje automático al conectar el túnel | `TunnelManager.swift:120,142` |
