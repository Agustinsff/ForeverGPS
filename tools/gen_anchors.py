"""Genera ForeverGPS/Anchors.lua: posición 3D de cada punto de vuelo clásico.

Fuente: datos de Guidelime ya instalados (taxi node -> NPC maestro de vuelo -> posición x, y, z).
Uso: python tools/gen_anchors.py <carpeta AddOns> <salida Anchors.lua>
"""
import re
import sys
from pathlib import Path

addons = Path(sys.argv[1])
out = Path(sys.argv[2])
data = addons / "Guidelime" / "Data"

fm_text = (data / "FlightmasterDB.lua").read_text(encoding="utf-8")
# solo el bloque base (contenido clásico), antes de los agregados por expansión
base = fm_text[fm_text.index("FM.flightmasterDB = {"):fm_text.index("if select(4, GetBuildInfo()) >= 20000")]
nodes = {}
for m in re.finditer(r'\[(\d+)\]\s*=\s*\{npcId\s*=\s*(\d+),\s*zone\s*=\s*"([^"]*)",\s*name\s*=\s*"([^"]*)"(?:,\s*place\s*=\s*"([^"]*)")?', base):
    node, npc, zone, _, place = m.groups()
    nodes[int(node)] = (int(npc), place or zone)

cr_text = (data / "Internal" / "CreaturesDB.lua").read_text(encoding="utf-8")
anchors = {}
for node, (npc, label) in sorted(nodes.items()):
    m = re.search(r"\n\s*\[%d\] = \{(.*?)\n\t\};" % npc, cr_text, re.S)
    if not m:
        continue
    body = m.group(1)
    p = re.search(r'\["mapid"\] = (\d+);\s*\["x"\] = (-?[\d.]+);\s*\["y"\] = (-?[\d.]+);\s*\["z"\] = (-?[\d.]+);', body)
    if not p:
        continue
    mapid, x, y, z = int(p.group(1)), float(p.group(2)), float(p.group(3)), float(p.group(4))
    if mapid not in (0, 1):
        continue
    anchors[node] = (x, y, z, mapid, label)

lines = [
    "-- Generado por tools/gen_anchors.py a partir de los datos de Guidelime. No editar a mano.",
    "-- [taxiNodeID] = { x (norte), y (oeste), z, continente, nombre }",
    "local _, GPS = ...",
    "GPS.Anchors = {",
]
for node, (x, y, z, mapid, label) in sorted(anchors.items()):
    label = label.replace('"', '\\"')
    lines.append(f'\t[{node}] = {{ {x:.2f}, {y:.2f}, {z:.2f}, {mapid}, "{label}" }},')
lines.append("}")
out.write_text("\n".join(lines) + "\n", encoding="utf-8")
print(f"{len(anchors)} anclas de {len(nodes)} puntos de vuelo")
