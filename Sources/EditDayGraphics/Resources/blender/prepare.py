"""Makes the working copy of a scene: modifiers frozen, hidden cutters dropped, smooth shading by angle.

Renders load this copy, so booleans are worked out once instead of on every frame. The original is opened and never saved.
"""
import bpy, hashlib, math, os, importlib.util, sys, time
sys.dont_write_bytecode = True


def load(name):
    spec = importlib.util.spec_from_file_location("editday_" + name, os.path.join(os.path.dirname(os.path.abspath(__file__)), name + ".py"))
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


ed = load("common")
j = ed.job()
ed.watch_parent()
s = ed.pick_scene(j.get("scene"))
began = time.time()
notes, live = [], set()

# What moves by itself can change shape on every frame.
MOVING = {"ARMATURE", "MESH_DEFORM", "HOOK", "CLOTH", "SOFT_BODY", "FLUID", "DYNAMIC_PAINT", "PARTICLE_SYSTEM", "PARTICLE_INSTANCE",
          "OCEAN", "WAVE", "MESH_CACHE", "MESH_SEQUENCE_CACHE", "COLLISION", "BUILD", "EXPLODE", "LINEART"}


def has_motion(datablock):
    d = getattr(datablock, "animation_data", None)
    return bool(d and (d.action or d.drivers or any(not t.mute for t in d.nla_tracks)))


anything_moves = any(has_motion(x) for group in (bpy.data.objects, bpy.data.meshes, bpy.data.shape_keys, bpy.data.node_groups,
                                                  bpy.data.curves, bpy.data.armatures, bpy.data.lattices) for x in group) \
    or any(o.constraints for o in s.objects) or bool(bpy.app.handlers.frame_change_pre)


def shape(o, dg):
    """Digest of the evaluated mesh in the object's own space."""
    e = o.evaluated_get(dg)
    m = e.to_mesh()
    import numpy as np
    v = np.empty(len(m.vertices) * 3, dtype=np.float32)
    m.vertices.foreach_get("co", v)
    h = hashlib.sha1(np.round(v, 5).tobytes()).hexdigest()
    n = (len(m.vertices), len(m.polygons), h)
    e.to_mesh_clear()
    return n


if bpy.context.view_layer.objects.active and bpy.context.object and bpy.context.object.mode != "OBJECT":
    bpy.ops.object.mode_set(mode="OBJECT")
for o in list(s.objects):  # linked objects cannot be changed; the copy gets its own
    if o.library or o.override_library:
        o.make_local()

# Hidden now but moving: its visibility may be animated too, so it counts as shown.
shown = [o for o in s.objects if o.type == "MESH" and (has_motion(o) or not o.hide_render) and not ed.hidden_by_collection(s, o)]
candidates = []
for o in shown:
    if not o.modifiers:
        continue
    if any(m.type in MOVING for m in o.modifiers) or (o.data.shape_keys and has_motion(o.data.shape_keys)) or o.particle_systems:
        live.add(o.name)
    else:
        candidates.append(o)

pose = s.frame_current
if anything_moves and candidates:
    frames = sorted({s.frame_start, (s.frame_start + s.frame_end) // 2, s.frame_end})
    seen = {}
    for f in frames:
        s.frame_set(f)
        dg = ed.view_layer(s).depsgraph
        for o in candidates:
            seen.setdefault(o.name, set()).add(shape(o, dg))
    live |= {n for n, shapes in seen.items() if len(shapes) > 1}
    s.frame_set(pose)

dg = ed.view_layer(s).depsgraph
dg.update()
makes_instances = {i.parent.original.name for i in dg.object_instances if i.is_instance and i.parent}
live |= {o.name for o in candidates if o.name in makes_instances}
frozen = {}
for o in candidates:
    if o.name not in live:
        frozen[o.name] = bpy.data.meshes.new_from_object(o.evaluated_get(dg), preserve_all_data_layers=True, depsgraph=dg)
for name, mesh in frozen.items():
    o = s.objects[name]
    o.modifiers.clear()
    o.data = mesh
if live:
    notes.append("shape changes by itself, kept live: " + ", ".join(sorted(live)[:6]))

# Cutters: hidden meshes nothing needs any more. Parents, camera targets and modifier inputs stay.
dropped = 0
for o in [o for o in s.objects if o.type == "MESH" and o not in shown and not o.children]:
    users = {type(u).__name__ for u in bpy.data.user_map(subset=[o]).get(o, set())}
    if users <= {"Collection", "Scene"}:
        bpy.data.objects.remove(o)
        dropped += 1

# Smooth by angle, except meshes with their own normals (imported CAD) and parts asked to stay flat.
angle, flat = j.get("smoothAngle", 30), {n.lower() for n in j.get("flat", [])}
smoothed = 0
if angle > 0:
    done = set()
    for o in s.objects:
        if o.type != "MESH" or o.data.name in done or o.data.library or o.data.has_custom_normals or o.data.shape_keys:
            continue
        if o.name.lower() in flat:
            o.data.shade_flat()
            continue
        done.add(o.data.name)
        o.data.shade_smooth()
        o.data.set_sharp_from_angle(angle=math.radians(angle))
        smoothed += 1

os.makedirs(os.path.dirname(j["output"]), exist_ok=True)
tmp = j["output"] + ".part.blend"
bpy.ops.wm.save_as_mainfile(filepath=tmp, copy=True, relative_remap=True, compress=False)
os.replace(tmp, j["output"])
ed.finish(j, {"frozen": len(frozen), "live": sorted(live), "dropped": dropped, "smoothed": smoothed,
              "seconds": round(time.time() - began, 2), "notes": notes})
