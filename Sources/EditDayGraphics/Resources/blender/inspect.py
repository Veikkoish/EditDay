"""Describes a .blend for picking a scene, a subject and a shot. Changes nothing."""
import bpy, os, importlib.util, sys
sys.dont_write_bytecode = True


def load(name):
    spec = importlib.util.spec_from_file_location("editday_" + name, os.path.join(os.path.dirname(os.path.abspath(__file__)), name + ".py"))
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


ed = load("common")
j = ed.job()
ed.watch_parent()


def dependencies():
    """Files the picture depends on besides the .blend itself."""
    images = set()
    for i in bpy.data.images:
        if i.source in {"FILE", "SEQUENCE", "MOVIE", "TILED"} and i.filepath and not i.packed_file:
            images.add(os.path.normpath(bpy.path.abspath(i.filepath, library=i.library)))
    libraries = {os.path.normpath(bpy.path.abspath(l.filepath)) for l in bpy.data.libraries}
    # Blender's own asset files move with every version and are baked into the frozen copy.
    own = {p for p in libraries if "/datafiles/assets/" in p or os.path.basename(p) == "geometry_nodes_essentials.blend"}
    return sorted(libraries - own), sorted(images)


def animated(o):
    d = o.animation_data
    return bool(d and (d.action or d.nla_tracks or d.drivers))


scenes = []
for s in bpy.data.scenes:
    try:
        items = ed.drawn(s)
    except Exception:  # a scene that cannot be evaluated is still worth listing
        items = []
    floor = ed.floors(items)
    parts = {}
    for i in items:
        if i.name not in floor:
            p = parts.setdefault(i.name, {"name": i.name, "size": 0, "polygons": 0})
            p["size"] = round(max(p["size"], i.size[2]), 4)
            p["polygons"] += i.polygons
    corners = [c for i in items if i.name not in floor for c in i.corners]
    lo, hi = ed.box(corners) if corners else (ed.Vector((0, 0, 0)),) * 2
    r = s.render
    materials = {slot.material.name for o in s.objects for slot in o.material_slots if slot.material and slot.material.users}
    scenes.append({
        "name": s.name, "active": s == bpy.context.scene, "camera": s.camera.name if s.camera else None,
        "cameras": [o.name for o in s.objects if o.type == "CAMERA"],
        "lights": sum(1 for o in s.objects if o.type == "LIGHT"),
        "fps": r.fps / r.fps_base, "frameStart": s.frame_start, "frameEnd": s.frame_end, "frameCurrent": s.frame_current,
        "engine": r.engine, "animated": [o.name for o in s.objects if animated(o)][:20],
        "size": [round(v, 4) for v in hi - lo], "polygons": sum(p["polygons"] for p in parts.values()),
        "floors": sorted(floor), "parts": sorted(parts.values(), key=lambda p: -p["size"])[:40], "partCount": len(parts),
        "collections": [c.name for c in s.collection.children_recursive if len(c.all_objects)][:20],
        "materials": sorted(materials)[:30],
    })
libraries, images = dependencies()
notes = []
missing = [p for p in libraries + images if not os.path.exists(p)]
if missing:
    notes.append("%d linked files are missing, e.g. %s" % (len(missing), os.path.basename(missing[0])))
scripts = [t.name for t in bpy.data.texts if t.use_module]
if scripts:
    notes.append("the file runs scripts when opened (%s); they are not run here" % ", ".join(scripts[:3]))
drivers = [o.name for o in bpy.data.objects if o.animation_data for d in o.animation_data.drivers if d.driver.type == "SCRIPTED" and not d.driver.is_simple_expression]
if drivers:
    notes.append("scripted drivers do not run here: %s" % ", ".join(sorted(set(drivers))[:5]))
ed.finish(j, {"scenes": scenes, "libraries": libraries, "images": images, "notes": notes,
              "version": ".".join(str(v) for v in bpy.data.version), "dirty": bpy.data.is_dirty})
