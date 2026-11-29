#!/usr/bin/env python3
"""
Analiza el registro de diagnóstico de Spoof (Documents/diag/AAAA-MM-DD.jsonl).

Uso:
  python3 tools/analizar_log.py REGISTRO.jsonl [más .jsonl…]
  python3 tools/analizar_log.py REGISTRO.jsonl --saltos 22:41 22:55:30
  python3 tools/analizar_log.py REGISTRO.jsonl --desde 22:30 --hasta 23:10

  --saltos   horas (HH:MM o HH:MM:SS, hora local del iPhone) en las que Buscar
             u otra app mostró tu ubicación real. Para cada una se dice si la
             simulación se cortó, si la app detectó una fuga, o si todo estaba
             correcto (=> la ubicación real llegó por otra vía del sistema).
  --ventana  segundos alrededor de cada salto que se revisan (por defecto 90).
  --hueco    segundos sin envíos que cuentan como corte (por defecto 8; el
             reenvío normal es cada 4 s).
  --desde/--hasta  limita el análisis a un intervalo (escenarios de P5).

Solo usa la biblioteca estándar (Python 3.9+).
"""

import argparse
import json
import sys
from datetime import datetime, timedelta


# ---------------------------------------------------------------- lectura

def parse_time(value):
    try:
        return datetime.fromisoformat(value)
    except (TypeError, ValueError):
        return None


def load_events(paths):
    events = []
    bad = 0
    for path in paths:
        with open(path, encoding="utf-8") as f:
            for line in f:
                line = line.strip()
                if not line:
                    continue
                try:
                    obj = json.loads(line)
                except ValueError:
                    bad += 1
                    continue
                t = parse_time(obj.get("t"))
                if t is None or "ev" not in obj:
                    bad += 1
                    continue
                obj["_t"] = t
                events.append(obj)
    events.sort(key=lambda e: e["_t"])
    return events, bad


def clock_on(day_ref, text):
    """'22:41' o '22:41:30' -> datetime del mismo día y zona que day_ref."""
    parts = [int(p) for p in text.split(":")]
    while len(parts) < 3:
        parts.append(0)
    return day_ref.replace(hour=parts[0], minute=parts[1], second=parts[2], microsecond=0)


def fmt(t):
    return t.strftime("%H:%M:%S") if t else "—"


def fmt_dur(seconds):
    seconds = int(round(seconds))
    h, rem = divmod(seconds, 3600)
    m, s = divmod(rem, 60)
    if h:
        return "%dh %02dm %02ds" % (h, m, s)
    if m:
        return "%dm %02ds" % (m, s)
    return "%ds" % s


# ---------------------------------------------------------------- estado

class Timeline:
    """Reconstruye el estado (red, app, simulación) en cualquier instante."""

    def __init__(self, events):
        self.events = events
        self.net = []   # (t, etiqueta)
        self.app = []   # (t, estado)
        self.sim = []   # (t, activa)
        self.lock = []  # (t, bloqueada)
        for e in events:
            ev, t = e["ev"], e["_t"]
            if ev == "net":
                self.net.append((t, net_label(e)))
            elif ev == "app":
                state = e.get("state")
                if state in ("active", "background", "foreground", "resign_active", "terminate"):
                    self.app.append((t, state))
                if state in ("locked", "unlocked"):
                    self.lock.append((t, state == "locked"))
            elif ev == "sim" and "active" in e:
                self.sim.append((t, bool(e["active"])))
            if ev == "boot" or (ev == "app" and e.get("state") == "terminate"):
                # La app se ha reiniciado (actualización, cierre): la sesión de
                # simulación no sobrevive; hasta un nuevo "sim active" no hay simulación.
                self.sim.append((t, False))
        self.boots = [e["_t"] for e in events if e["ev"] == "boot"]

    @staticmethod
    def _at(series, t, default=None):
        value = default
        for ts, v in series:
            if ts > t:
                break
            value = v
        return value

    def net_at(self, t):
        return self._at(self.net, t, "desconocida")

    def app_at(self, t):
        return self._at(self.app, t, "desconocido")

    def locked_at(self, t):
        return self._at(self.lock, t, False)

    def sim_active_at(self, t):
        explicit = self._at(self.sim, t, None)
        if explicit is not None:
            return explicit
        # Sin evento "sim" previo: activa si hubo un envío correcto en los 10 s anteriores.
        return any(e["ev"] == "send" and e.get("result") == "ok"
                   and timedelta(0) <= t - e["_t"] <= timedelta(seconds=10)
                   for e in self.events)


def net_label(e):
    if e.get("wifi"):
        return "WiFi"
    if e.get("cellular"):
        return "datos móviles"
    return "sin red (modo avión)"


# ---------------------------------------------------------------- análisis

def send_gaps(events, timeline, threshold, restarts=False):
    """Huecos entre envíos consecutivos mientras la simulación está activa.

    Un hueco con un reinicio de la app ("boot") dentro no es un corte de la
    simulación: es una actualización o un cierre. Con restarts=True se
    devuelven esos huecos; por defecto, solo los cortes reales.
    """
    sends = [e for e in events if e["ev"] == "send"]
    gaps = []
    for prev, cur in zip(sends, sends[1:]):
        delta = (cur["_t"] - prev["_t"]).total_seconds()
        if delta <= threshold or not timeline.sim_active_at(prev["_t"] + timedelta(seconds=1)):
            continue
        has_boot = any(prev["_t"] < b <= cur["_t"] for b in timeline.boots)
        if has_boot == restarts:
            gaps.append((prev["_t"], cur["_t"], delta))
    return gaps


def is_leak(e):
    return (e["ev"] == "selfcheck" and e.get("mismatch") is True
            and e.get("kind") != "pre_sim")


def summary(events, timeline, threshold):
    out = []
    start, end = events[0]["_t"], events[-1]["_t"]
    out.append("PERIODO      %s → %s  (%s)" % (fmt(start), fmt(end), fmt_dur((end - start).total_seconds())))

    sends = [e for e in events if e["ev"] == "send"]
    ok = sum(1 for e in sends if e.get("result") == "ok")
    failed = [e for e in sends if e.get("result") != "ok"]
    out.append("ENVÍOS       %d correctos, %d fallidos" % (ok, len(failed)))
    for e in failed[:10]:
        out.append("               ✗ %s  %s (code %s)" % (fmt(e["_t"]), e.get("result"), e.get("code")))
    if len(failed) > 10:
        out.append("               … y %d más" % (len(failed) - 10))

    gaps = send_gaps(events, timeline, threshold)
    if gaps:
        out.append("CORTES       %d huecos > %ds con la simulación activa:" % (len(gaps), threshold))
        for a, b, d in gaps[:15]:
            out.append("               %s → %s  (%s)  red: %s, app: %s%s" % (
                fmt(a), fmt(b), fmt_dur(d), timeline.net_at(a), timeline.app_at(a),
                ", bloqueado" if timeline.locked_at(a) else ""))
    else:
        out.append("CORTES       ninguno (ningún hueco > %ds con la simulación activa)" % threshold)
    restarts = send_gaps(events, timeline, threshold, restarts=True)
    if restarts:
        out.append("REINICIOS    %d huecos por reinicio de la app (actualización o cierre; no son cortes):" % len(restarts))
        for a, b, d in restarts[:10]:
            out.append("               %s → %s  (%s)" % (fmt(a), fmt(b), fmt_dur(d)))
    if timeline.boots:
        out.append("ARRANQUES    " + ", ".join(fmt(b) for b in timeline.boots[:12]))

    errors = [e for e in events if e["ev"] == "ffi_error"]
    if errors:
        by_stage = {}
        for e in errors:
            by_stage.setdefault(e.get("stage", "?"), []).append(e)
        out.append("ERRORES      " + ", ".join("%s: %d" % (k, len(v)) for k, v in sorted(by_stage.items())))
        for e in errors[:5]:
            out.append("               %s  [%s] %s" % (fmt(e["_t"]), e.get("stage"), (e.get("msg") or "")[:100]))
    opens = [e for e in events if e["ev"] == "dvt_open"]
    out.append("SESIONES DVT %d abiertas%s" % (
        len(opens), (" (reconexiones: %d)" % (len(opens) - 1)) if len(opens) > 1 else ""))

    checks = [e for e in events if e["ev"] == "selfcheck" and "lat" in e]
    leaks = [e for e in checks if is_leak(e)]
    not_sim = [e for e in checks if e.get("simulated") is False and e.get("kind") != "pre_sim"]
    pre = sum(1 for e in checks if e.get("kind") == "pre_sim")
    ages = [e.get("age_s", 0) for e in checks if e.get("kind") == "tick"]
    out.append("SELFCHECK    %d lecturas, %d discrepancias, %d no simuladas, %d pre_sim%s" % (
        len(checks), len(leaks), len(not_sim), pre,
        (", antigüedad máx. de tick %ss" % max(ages)) if ages else ""))
    for e in leaks[:10]:
        out.append("               ⚠ %s  %.5f, %.5f  a %s m del punto  simulated=%s  red: %s" % (
            fmt(e["_t"]), e["lat"], e["lon"], e.get("dist_to_sim_m", "?"), e.get("simulated"),
            timeline.net_at(e["_t"])))

    warnings = [e for e in events if e["ev"] == "tunnel" and e.get("level") == "warning"]
    if warnings:
        out.append("AVISOS TÚNEL %d (normal con datos móviles y simulación activa)" % len(warnings))

    for e in [e for e in events if e["ev"] == "route_plan"]:
        out.append("PLAN RUTA    %s %-5s %d m, %s, media %s km/h, puntos con límite %s/%s, limita: %s" % (
            fmt(e["_t"]), e.get("phase"), e.get("distance_m", 0), fmt_dur(e.get("duration_s", 0)),
            e.get("avg_kmh"), e.get("with_limit"), e.get("points"), e.get("limited_by")))
        if "osm_ways" in e:
            out.append("               OSM: %s vías (%s inferidas), tramos fallidos %s/%s, %s peticiones, %s; errores: %s" % (
                e.get("osm_ways"), e.get("osm_inferred"), e.get("osm_chunks_failed"), e.get("osm_chunks"),
                e.get("osm_requests"), fmt_dur(e.get("osm_ms", 0) / 1000), "; ".join(e.get("osm_errors") or []) or "ninguno"))
    for e in [e for e in events if e["ev"] == "route_replan"]:
        out.append("REPLAN       %s en %s m: duración %s → %s" % (
            fmt(e["_t"]), e.get("s"), fmt_dur(e.get("old_duration_s", 0)), fmt_dur(e.get("new_duration_s", 0))))

    starts = [e for e in events if e["ev"] == "route_start"]
    for start_ev in starts:
        end_ev = next((e for e in events if e["ev"] == "route_end" and e["_t"] >= start_ev["_t"]), None)
        ticks = [e for e in events if e["ev"] == "route_tick"
                 and start_ev["_t"] <= e["_t"] <= (end_ev["_t"] if end_ev else e["_t"])]
        skipped = sum(1 for e in ticks if e.get("skipped"))
        send_ms = [e.get("send_ms", 0) for e in ticks if "send_ms" in e]
        speeds = [e.get("v_kmh", 0) for e in ticks if "v_kmh" in e]
        real = (end_ev["_t"] - start_ev["_t"]).total_seconds() if end_ev else None
        out.append("RUTA         %s %s, %d m, prevista %s, real %s, fin: %s" % (
            fmt(start_ev["_t"]), start_ev.get("mode"), start_ev.get("distance_m", 0),
            fmt_dur(start_ev.get("duration_s", 0)),
            fmt_dur(real) if real is not None else "sin terminar",
            end_ev.get("reason") if end_ev else "—"))
        if ticks:
            out.append("               ticks registrados %d, saltados %d, envío máx. %s ms, velocidad máx. %s km/h" % (
                len(ticks), skipped, max(send_ms) if send_ms else "—", max(speeds) if speeds else "—"))

    recon = [e for e in events if e["ev"] in ("reconnect", "route_reconnecting", "route_reconnected")]
    if recon:
        out.append("RECONEXIÓN   " + " · ".join(
            "%s %s%s" % (fmt(e["_t"]), e.get("step", e["ev"].replace("route_", "ruta ")),
                         (" (%ss)" % e["after_s"]) if "after_s" in e else "")
            for e in recon[:20]))

    flows = [e for e in events if e["ev"] == "flow"]
    if flows:
        out.append("FLUJO AVIÓN  " + " → ".join(
            "%s %s" % (fmt(e["_t"]), e.get("step")) for e in flows[:20]))

    # Tiempo por red con la simulación activa.
    out.append("RED          al inicio: %s" % timeline.net_at(start))
    last = timeline.net_at(start)
    for t, label in timeline.net:
        if start < t <= end and label != last:
            out.append("               %s  %s" % (fmt(t), label))
            last = label
    # Tiempo bloqueado.
    locked_total = 0.0
    since = start if timeline.locked_at(start) else None
    for t, locked in timeline.lock:
        if not (start < t <= end):
            continue
        if locked and since is None:
            since = t
        elif not locked and since is not None:
            locked_total += (t - since).total_seconds()
            since = None
    if since is not None:
        locked_total += (end - since).total_seconds()
    out.append("BLOQUEADO    %s en total" % fmt_dur(locked_total))
    return out


def jump_report(events, timeline, jump, window, threshold):
    lo, hi = jump - timedelta(seconds=window), jump + timedelta(seconds=window)
    near = [e for e in events if lo <= e["_t"] <= hi]
    sends = [e for e in near if e["ev"] == "send"]
    failed = [e for e in sends if e.get("result") != "ok"]
    gaps = [g for g in send_gaps(events, timeline, threshold) if g[0] <= hi and g[1] >= lo]
    errors = [e for e in near if e["ev"] == "ffi_error"]
    checks = [e for e in near if e["ev"] == "selfcheck" and "lat" in e]
    leaks = [e for e in checks if is_leak(e)]
    sim_ok = [e for e in checks if e.get("simulated") is True and not e.get("mismatch")]

    lines = ["SALTO %s  (revisado %s → %s)" % (fmt(jump), fmt(lo), fmt(hi)),
             "  estado: simulación %s, red: %s, app: %s%s" % (
                 "activa" if timeline.sim_active_at(jump) else "NO activa",
                 timeline.net_at(jump), timeline.app_at(jump),
                 ", pantalla bloqueada" if timeline.locked_at(jump) else ""),
             "  envíos: %d correctos, %d fallidos; huecos > %ds: %d; errores: %d" % (
                 len(sends) - len(failed), len(failed), threshold, len(gaps), len(errors)),
             "  selfcheck: %d lecturas, %d simuladas y en el punto, %d discrepancias" % (
                 len(checks), len(sim_ok), len(leaks))]

    if not timeline.sim_active_at(jump):
        verdict = "SIN SIMULACIÓN ACTIVA en ese momento: es normal ver la ubicación real."
    elif failed or gaps or errors:
        verdict = "CORTE DE LA SIMULACIÓN: hubo fallos o huecos de envío. Causa en Spoof/iOS, no en Buscar."
    elif leaks:
        verdict = "FUGA DETECTADA POR LA APP: la propia app leyó una ubicación distinta de la simulada."
    elif not sends:
        verdict = "SIN DATOS: no hay envíos en la ventana (¿app cerrada o registro de otro día?)."
    elif not checks:
        verdict = ("SIMULACIÓN SIN CORTES, pero sin selfcheck en la ventana. Probablemente Buscar "
                   "usa otra vía; amplía --ventana para confirmarlo.")
    else:
        verdict = ("SIMULACIÓN CORRECTA: envíos sin cortes y la app ve la ubicación simulada. "
                   "La ubicación real llegó a Buscar por OTRA VÍA del sistema.")
    lines.append("  => " + verdict)
    return lines


# ---------------------------------------------------------------- main

def main():
    ap = argparse.ArgumentParser(description="Analiza el registro de diagnóstico de Spoof.")
    ap.add_argument("files", nargs="+", help="archivos .jsonl exportados")
    ap.add_argument("--saltos", nargs="*", default=[], help="horas de los saltos vistos en Buscar")
    ap.add_argument("--ventana", type=int, default=90, help="segundos alrededor de cada salto")
    ap.add_argument("--hueco", type=int, default=8, help="segundos sin envíos que cuentan como corte")
    ap.add_argument("--desde", help="HH:MM[:SS] inicio del intervalo")
    ap.add_argument("--hasta", help="HH:MM[:SS] fin del intervalo")
    args = ap.parse_args()

    events, bad = load_events(args.files)
    if not events:
        sys.exit("El registro está vacío o no es válido.")

    ref = events[0]["_t"]
    if args.desde or args.hasta:
        lo = clock_on(ref, args.desde) if args.desde else events[0]["_t"]
        hi = clock_on(ref, args.hasta) if args.hasta else events[-1]["_t"]
        timeline_all = Timeline(events)   # estado previo al intervalo incluido
        events = [e for e in events if lo <= e["_t"] <= hi]
        if not events:
            sys.exit("No hay eventos entre %s y %s." % (fmt(lo), fmt(hi)))
        timeline = timeline_all
    else:
        timeline = Timeline(events)

    print("=" * 72)
    print("REGISTRO DE SPOOF  —  %d eventos%s" % (len(events), (", %d líneas inválidas" % bad) if bad else ""))
    print("=" * 72)
    for line in summary(events, timeline, args.hueco):
        print(line)

    if args.saltos:
        print()
        print("=" * 72)
        print("SALTOS A LA UBICACIÓN REAL")
        print("=" * 72)
        all_events = load_events(args.files)[0]
        for text in args.saltos:
            jump = clock_on(ref, text)
            for line in jump_report(all_events, timeline, jump, args.ventana, args.hueco):
                print(line)
            print()


if __name__ == "__main__":
    main()
