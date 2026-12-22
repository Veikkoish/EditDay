"""Shared helpers for EditDay's Blender scripts. Loaded by path (see `load` in each script), never installed."""
import bpy, json, math, os, sys, threading, time
from mathutils import Vector


def job():
    """The job file named after `--`."""
    with open(sys.argv[sys.argv.index("--") + 1]) as f:
        return json.load(f)


def finish(j, result):
    """Writes the result file last and in one step: its presence means the script got to the end."""
    tmp = j["result"] + ".tmp"
    with open(tmp, "w") as f:
        json.dump(result, f)
    os.replace(tmp, j["result"])


def say(*parts):
    print("EDITDAY", *parts, flush=True)


def fail(message):
    """`raise ed.fail("…")`: stops, and tells EditDay why in one line."""
    say("error", " ".join(str(message).split()))
    return SystemExit(1)


def watch_parent():
    """Stops when the program that started Blender is gone, so a killed `eday` leaves no render behind."""
    parent = os.getppid()

    def check(*_):
        if os.getppid() != parent:
            os._exit(9)

    def loop():
        while True:
            check()
            time.sleep(1)

    threading.Thread(target=loop, daemon=True).start()
    bpy.app.handlers.render_pre.append(check)


def pick_scene(name):
    s = bpy.data.scenes.get(name) if name else bpy.context.scene
    if s is None:
        raise fail("no scene named %r (scenes: %s)" % (name, ", ".join(x.name for x in bpy.data.scenes)))
    if bpy.context.window:
        bpy.context.window.scene = s
    return s


def view_layer(s):
    return next((v for v in s.view_layers if v.use), s.view_layers[0])


SOLID = {"MESH", "CURVE", "SURFACE", "META", "FONT", "CURVES", "POINTCLOUD", "VOLUME", "GREASEPENCIL"}


class Drawn:
    """One object or instance that shows up in a render."""

    def __init__(self, inst):
        o = inst.object
        self.name = (inst.parent if inst.is_instance else o).original.name
        self.source = o.original.name
        self.matrix = inst.matrix_world.copy()
        self.corners = [self.matrix @ Vector(c) for c in o.bound_box]
        d = [max(c[i] for c in self.corners) - min(c[i] for c in self.corners) for i in range(3)]
        self.size = sorted(d)
        self.type = o.type
        self.polygons = len(o.data.polygons) if o.type == "MESH" else 0


def has_surface(o):
    """False for loose edges and for curves used only as paths."""
    if o.type == "MESH":
        return len(o.data.polygons) > 0
    if o.type in {"CURVE", "SURFACE", "FONT", "META"}:
        m = o.to_mesh()
        count = len(m.polygons) if m else 0
        o.to_mesh_clear()
        return count > 0
    return True


def drawn(s):
    """Everything the render shows, instances included."""
    dg = view_layer(s).depsgraph
    dg.update()
    out = []
    for inst in dg.object_instances:
        o = inst.object
        base = (inst.parent if inst.is_instance else o).original
        if o.type not in SOLID or base.hide_render or not inst.show_self or hidden_by_collection(s, base):
            continue
        if not has_surface(o):
            continue
        item = Drawn(inst)
        if item.size[2] > 0:
            out.append(item)
    return out


_hidden = {}


def hidden_by_collection(s, o):
    """In a collection switched off for renders. An object in several collections shows if any of them does."""
    if s.name not in _hidden:
        shown, everything = set(), set()

        def walk(layer, off):
            off = off or layer.collection.hide_render or layer.exclude
            for x in layer.collection.objects:
                everything.add(x.name)
                if not off:
                    shown.add(x.name)
            for child in layer.children:
                walk(child, off)

        walk(view_layer(s).layer_collection, False)
        _hidden[s.name] = everything - shown
    return o.name in _hidden[s.name]


def off_in_viewport(s, o):
    """Hidden in Blender's 3D view, by itself or by its collection."""
    return not o.visible_get(view_layer=view_layer(s))


def floors(items):
    """Names of planes and backdrops far larger than anything else in the scene."""
    biggest = {}
    for i in items:
        biggest[i.name] = max(biggest.get(i.name, 0), i.size[2])
    order = sorted(biggest.values(), reverse=True)
    out = set()
    for i in items:
        others = [v for n, v in biggest.items() if n != i.name and n not in out]
        if not others:
            continue
        flat = i.size[0] <= 0.02 * i.size[2]
        simple = i.type == "MESH" and i.polygons <= 400
        if i.size[2] > 3 * max(others) and (flat or simple):
            out.add(i.name)
    # Two stacked planes hide each other from the test above.
    if not out and len(order) > 2 and order[1] > 3 * order[2]:
        out = {i.name for i in items if i.size[2] >= order[1] and i.size[0] <= 0.02 * i.size[2]}
    return out


def plain(o):
    """A bare backdrop, as opposed to a prop such as a cutting mat."""
    if o.type != "MESH" or len(o.data.polygons) > 400:
        return False
    trees = [x.material.node_tree for x in o.material_slots if x.material and x.material.node_tree]
    return not any(n.type == "TEX_IMAGE" for t in trees for n in t.nodes)


def children(o):
    return [o] + [c for k in o.children for c in children(k)]


def named(s, names):
    """Objects called by `names`: object or collection names, exact first, then as part of a name."""
    out, missing = set(), []
    objects = {o.name: o for o in s.objects}
    collections = {c.name: c for c in s.collection.children_recursive}
    for name in names:
        low = name.lower()
        hit = [o for n, o in objects.items() if n.lower() == low]
        group = [c for n, c in collections.items() if n.lower() == low]
        if not hit and not group:
            hit = [o for n, o in objects.items() if low in n.lower()]
            group = [c for n, c in collections.items() if low in n.lower()] if not hit else []
        if not hit and not group:
            missing.append(name)
        for c in group:
            hit += list(c.all_objects)
        for o in hit:
            out.update(x.name for x in children(o))
    if missing:
        raise fail("nothing in the file is called %s (try: %s)" % (
            ", ".join(repr(m) for m in missing), ", ".join(sorted(objects)[:20])))
    return out


def box(corners):
    lo = Vector([min(c[i] for c in corners) for i in range(3)])
    hi = Vector([max(c[i] for c in corners) for i in range(3)])
    return lo, hi


def smoothstep(t):
    t = min(1.0, max(0.0, t))
    return t * t * (3 - 2 * t)


def direction(azimuth, height):
    """From the subject towards the camera. Azimuth 0 is the front (-Y), positive goes to the right."""
    a, h = math.radians(azimuth), math.radians(height)
    return Vector((math.sin(a) * math.cos(h), -math.cos(a) * math.cos(h), math.sin(h)))
