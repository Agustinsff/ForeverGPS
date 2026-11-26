"""Simula el localizador de ForeverGPS fuera del juego.

Ejecuta Locator.lua real con funciones del juego falsas: el jugador camina por Ragefire Chasm y
C_Navigation.GetDistance devuelve la distancia real al punto de vuelo seguido (con un error de
posición del ancla de hasta `--offset` yardas, como el que hay entre maestro de vuelo y nodo).
Uso: python tools/simulate.py [ruta a lupa] [--offset 3] [--seed 1]
"""
import math
import random
import sys
from pathlib import Path

args = sys.argv[1:]
if args and not args[0].startswith("--"):
    sys.path.insert(0, args.pop(0))
opts = dict(zip(args[::2], args[1::2]))
offset = float(opts.get("--offset", 3))
noise = float(opts.get("--noise", 0.5))
random.seed(int(opts.get("--seed", 1)))

from lupa import lua51

root = Path(__file__).resolve().parent.parent / "ForeverGPS"
lua = lua51.LuaRuntime(unpack_returned_tuples=True)

sim = {"t": 0.0, "pin": None, "pos": (-250.0, 150.0, -18.0)}
frames = []


def get_time():
    return sim["t"]


lua.execute("""
Enum = { SuperTrackingMapPinType = { TaxiNode = 2 } }
SuperTrackedFrame = { SetAlpha = function() end }
function hooksecurefunc() end
""")
g = lua.globals()
g.GetTime = get_time


def create_frame(*_):
    f = lua.eval("{}")
    store = {}

    def set_script(_self, name, fn):
        store[name] = fn
    f.Hide = lambda *_: None
    f.Show = lambda *_: None
    f.SetScript = set_script
    f.RegisterEvent = lambda *_: None
    frames.append(store)
    return f


g.CreateFrame = create_frame
g.IsPlayerMoving = lambda: False

gps = lua.eval("{}")
for name in ("Anchors.lua", "Locator.lua"):
    chunk = lua.execute("return function(src, name) return loadstring(src, name) end")(
        (root / name).read_text(encoding="utf-8"), name)
    chunk("ForeverGPS", gps)

# posición "real" de cada nodo: la del maestro de vuelo más un desvío aleatorio
truth = {}
for node_id, a in gps.Anchors.items():
    ang = random.uniform(0, 2 * math.pi)
    r = random.uniform(0, offset)
    truth[node_id] = (a[1] + r * math.cos(ang), a[2] + r * math.sin(ang), a[3] + random.uniform(-1, 1))


def set_pin(kind, node_id):
    sim["pin"] = node_id


def get_pin():
    return 2, sim["pin"]


def get_distance():
    p = sim["pin"]
    if p is None:
        return 0
    ax, ay, az = truth[p]
    x, y, z = sim["pos"]
    return math.sqrt((x - ax) ** 2 + (y - ay) ** 2 + (z - az) ** 2) + random.uniform(-noise, noise)


g.C_SuperTrack = lua.table_from({
    "SetSuperTrackedMapPin": set_pin, "GetSuperTrackedMapPin": get_pin,
    "ClearSuperTrackedMapPin": lambda: None, "GetSuperTrackedQuestID": lambda: 0,
    "IsSuperTrackingUserWaypoint": lambda: False,
})
g.C_Navigation = lua.table_from({"GetDistance": get_distance})

L = gps.Locator
center = lua.table_from([-206.7, 83.4, 0])  # centro del piso de Ragefire (DR.Floors[213])
print("Start:", L.Start(389, center))
names = [str(a.name) for a in L.anchors.values()]
print("anclas:", ", ".join(names))
on_update = [s["OnUpdate"] for s in frames if "OnUpdate" in s][0]
on_event = [s["OnEvent"] for s in frames if "OnEvent" in s][0]
was_moving = False
still_points = []

# recorrido: 5 s quieto, 10 s hacia el este, 6 s girando hacia el norte, 4 s quieto
dt = 1 / 60
errors = []
heading_errors = []
while sim["t"] < 25:
    t = sim["t"]
    x, y, z = sim["pos"]
    vx = vy = 0.0
    if 5 <= t < 15:
        vx, vy = 0.0, -7.0          # este = -y
    elif 15 <= t < 21:
        vx, vy = 7.0, 0.0           # norte = +x
    sim["pos"] = (x + vx * dt, y + vy * dt, z)
    is_moving = bool(vx or vy)
    if is_moving != was_moving:
        on_event(None, "PLAYER_STARTED_MOVING" if is_moving else "PLAYER_STOPPED_MOVING")
        was_moving = is_moving
    shown = L.Get()  # el mapa pide la posición en cada cuadro
    if shown and shown[0] is not None and (t < 5 and t > 2 or t > 23):
        still_points.append((t > 23, shown[0], shown[1]))
    on_update()
    sim["t"] = t + dt
    if int(sim["t"] * 60) % 30 == 0:
        res = L.Get()
        if res and res[0] is not None:
            ex, ey = res[0] - sim["pos"][0], res[1] - sim["pos"][1]
            err = math.hypot(ex, ey)
            errors.append((sim["t"], err))
            line = f"t={sim['t']:5.1f}s error={err:5.1f} yd rms={res[4]:4.1f} z={res[2]:6.1f}"
            if vx or vy:
                want = math.atan2(vy, vx)
                if res[3] is not None:
                    d = abs((res[3] - want + math.pi) % (2 * math.pi) - math.pi)
                    heading_errors.append(d)
                    line += f" rumbo±{math.degrees(d):4.0f}°"
            print(line)
        else:
            print(f"t={sim['t']:5.1f}s sin posición ({L.status})")

for late in (False, True):
    pts = [(a, b) for l, a, b in still_points if l == late]
    if pts:
        sx = max(a for a, _ in pts) - min(a for a, _ in pts)
        sy = max(b for _, b in pts) - min(b for _, b in pts)
        print(f"quieto ({'final' if late else 'inicio'}): el punto se mueve {max(sx, sy):.2f} yd como mucho")
if errors:
    vals = sorted(e for _, e in errors)
    print(f"\nlecturas con posición: {len(vals)}  mediana {vals[len(vals)//2]:.1f} yd  peor {vals[-1]:.1f} yd")
