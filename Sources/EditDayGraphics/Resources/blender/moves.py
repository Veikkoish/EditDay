"""Shots where the subject itself changes: pulled apart or put together, and built up from wireframe to real materials.

shot.py hands over its names (scene, subject, timing, camera helpers) as `x`. Everything changes in memory only.
"""
import bpy, math
from types import SimpleNamespace
from mathutils import Matrix, Vector


# MARK: Exploded view

def loosened(x):
    """The subject's objects, each free of its parent, with the middle and corners of what it shows."""
    shown = {}
    for i in x.subject:
        shown.setdefault(i.name, []).extend(i.corners)
    objects = [x.s.objects[n] for n in shown]
    placed = {o.name: o.matrix_world.copy() for o in objects}
    for o in objects:
        o.constraints.clear()
        o.animation_data_clear()
        o.parent = None
    for o in objects:
        o.matrix_world = placed[o.name]
    out = []
    for o in objects:
        lo, hi = x.ed.box(shown[o.name])
        out.append(SimpleNamespace(object=o, matrix=placed[o.name], corners=shown[o.name], middle=(lo + hi) / 2, size=(hi - lo).length, lo=lo, hi=hi))
    return out


def gathered(parts, radius):
    """Parts in groups that move together: screws, labels and other small things go with the nearest larger part."""
    large = [p for p in parts if p.size > 0.12 * radius] or parts
    groups = {id(p): [p] for p in large}

    def gap(p, q):
        return sum(max(q.lo[i] - p.middle[i], p.middle[i] - q.hi[i], 0) ** 2 for i in range(3))

    for p in parts:
        if id(p) not in groups:
            groups[id(min(large, key=lambda q: (gap(p, q), (q.middle - p.middle).length)))].append(p)
    return [groups[id(p)] for p in large]


def explode(context):
    """Parts move out from the middle, or apart along one axis; `reverse` puts them together."""
    x = SimpleNamespace(**context)
    v, radius = x.v, x.radius
    groups = gathered(loosened(x), radius)
    if len(groups) < 2:
        raise x.ed.fail("this model is one joined part (%s), so there is nothing to pull apart; it needs separate objects "
                        "(in a copy of the file: Edit Mode, P, By Loose Parts)" % groups[0][0].object.name)
    amount, direction = x.number("amount", 1.0), v.get("direction", "out")
    if direction == "out":
        offsets = [(g[0].middle - x.center) * amount for g in groups]
        order = [o.length for o in offsets]
        if max(order) < 0.15 * radius * amount:
            direction = "z"
            x.notes.append("all parts share one middle, so they move apart upwards instead")
    if direction != "out":
        axis = "xyz".index(direction)
        levels = []  # parts at the same height stay together
        for g in sorted(groups, key=lambda g: g[0].middle[axis]):
            if not levels or g[0].middle[axis] - levels[-1][0][0].middle[axis] > 0.03 * radius:
                levels.append([])
            levels[-1].append(g)
        spread = 1.6 * radius * amount
        unit = Vector([1 if i == axis else 0 for i in range(3)])
        place = {id(g): n / max(1, len(levels) - 1) - 0.5 for n, level in enumerate(levels) for g in level}
        offsets = [unit * spread * place[id(g)] for g in groups]
        order = [abs(place[id(g)]) for g in groups]

    if v.get("floor") != "keep":
        for name in x.floor:
            x.s.objects[name].hide_render = True
    # Frame the parts where they end up, so nothing leaves the picture.
    apart = [c + o for g, o in zip(groups, offsets) for p in g for c in p.corners]
    lo, hi = x.ed.box(apart + x.corners)
    kept = {k: v.pop(k) for k in ("amount",) if k in v}  # it means the parts here, not the camera
    base = x.camera_move(v.get("move", "orbit"), apart + x.corners)
    v.update(kept)
    x.camera.settle(x.s.camera, base.distance, (hi - lo).length / 2)

    hold, stagger = x.number("hold", 0.2), x.number("stagger", 0.3)
    far = max(order) or 1
    reverse = bool(v.get("reverse"))
    ready = 0.06  # a moment to see the whole thing first
    for g, offset, rank in zip(groups, offsets, order):
        late = stagger * 0.6 * (1 - rank / far)  # the outermost parts leave first
        for p in g:
            def at(k, matrix=p.matrix):
                t = (k / max(1, x.total - 1) - ready) / max(1e-6, 1 - hold - ready)
                if reverse:
                    t = 1 - t
                return Matrix.Translation(offset * x.ed.smoothstep((t - late) / max(1e-6, 1 - stagger * 0.6))) @ matrix
            x.keyed(p.object, at)
    x.notes.append("%d parts move %s" % (len(groups), "together" if reverse else "apart"))
    return base


# MARK: Build-up

CLAY, DARK, LINE = (0.55, 0.54, 0.52, 1), (0.012, 0.012, 0.014, 1), (0.75, 0.78, 0.82, 1)


def edge_strength(x, o, distance):
    """Fainter lines where the mesh is so dense that they would fill the surface."""
    if o.type != "MESH" or not o.data.edges:
        return 0.5
    mesh, step = o.data, max(1, len(o.data.edges) // 400)
    lengths = sorted((mesh.vertices[e.vertices[0]].co - mesh.vertices[e.vertices[1]].co).length for e in list(mesh.edges)[::step])
    pixel = 2 * distance * 18 / x.number("lens", 60) / x.height
    typical = lengths[len(lengths) // 2] * max(o.matrix_world.to_scale()) / max(pixel, 1e-9)
    return min(1, max(0.10, (typical - 1) / 9))


def staged(x, material, strength, stages):
    """Adds the two earlier looks in front of a material's own; two heights rise through the subject and uncover the next."""
    t = material.node_tree
    out = t.get_output_node("EEVEE") or next((n for n in t.nodes if n.type == "OUTPUT_MATERIAL"), None)
    if out is None:
        out = t.nodes.new("ShaderNodeOutputMaterial")
    own = out.inputs["Surface"].links[0].from_socket if out.inputs["Surface"].links else None
    add, link = t.nodes.new, t.links.new
    clay, dark, line = add("ShaderNodeBsdfPrincipled"), add("ShaderNodeEmission"), add("ShaderNodeEmission")
    clay.inputs["Base Color"].default_value, clay.inputs["Roughness"].default_value = CLAY, 0.6
    dark.inputs["Color"].default_value = DARK
    line.inputs["Color"].default_value, line.inputs["Strength"].default_value = LINE, 0.9
    wire, faint, drawing = add("ShaderNodeWireframe"), add("ShaderNodeMath"), add("ShaderNodeMixShader")
    wire.use_pixel_size = True
    wire.inputs["Size"].default_value = 0.9 * x.height / 960
    faint.operation, faint.inputs[1].default_value = "MULTIPLY", strength
    link(wire.outputs[0], faint.inputs[0])
    link(faint.outputs[0], drawing.inputs[0]); link(dark.outputs[0], drawing.inputs[1]); link(line.outputs[0], drawing.inputs[2])
    place, split = add("ShaderNodeNewGeometry"), add("ShaderNodeSeparateXYZ")
    link(place.outputs["Position"], split.inputs[0])
    before = drawing.outputs[0]
    low, high = x.lo.z, x.hi.z
    soft = 0.06 * max(high - low, 1e-6)
    for (begin, end), after in zip(stages, (clay.outputs[0], own)):
        if after is None:
            continue
        front, below, mix = add("ShaderNodeValue"), add("ShaderNodeMapRange"), add("ShaderNodeMixShader")
        for k, z in ((begin, low - 2 * soft), (end, high + 2 * soft)):
            front.outputs[0].default_value = z
            front.outputs[0].keyframe_insert("default_value", frame=x.when(k))
        # 1 below the front, 0 above it.
        gap = add("ShaderNodeMath")
        gap.operation = "SUBTRACT"
        link(front.outputs[0], gap.inputs[0]); link(split.outputs["Z"], gap.inputs[1])
        below.inputs["From Min"].default_value, below.inputs["From Max"].default_value = -soft, soft
        link(gap.outputs[0], below.inputs["Value"])
        link(below.outputs[0], mix.inputs[0]); link(before, mix.inputs[1]); link(after, mix.inputs[2])
        before = mix.outputs[0]
    link(before, out.inputs["Surface"])


def buildup(context):
    """Wireframe, then clay, then the real materials, rising through the subject."""
    x = SimpleNamespace(**context)
    base = x.camera_move(x.v.get("move", "orbit"))
    hold, last = x.number("hold", 0.2), x.total - 1
    span = last * (1 - hold)
    stages = [(0.10 * span, 0.50 * span), (0.55 * span, span)]
    done = {}
    for name in x.parts:
        o = x.s.objects[name]
        # Instances show other objects' meshes.
        for shown in ([o] if o.type != "EMPTY" else list(o.instance_collection.all_objects) if o.instance_collection else []):
            if shown.type not in x.ed.SOLID or not hasattr(shown.data, "materials"):
                continue
            strength = round(edge_strength(x, shown, base.distance), 1)
            if not shown.material_slots:
                shown.data.materials.append(x.studio.make_material("clay"))
            for slot in shown.material_slots:
                key = (slot.material.name if slot.material else "", strength)
                if key not in done:
                    m = slot.material.copy() if slot.material else x.studio.make_material("clay").copy()
                    if m.node_tree is None:
                        m.use_nodes = True
                    staged(x, m, strength, stages)
                    done[key] = m
                slot.link = "OBJECT"
                slot.material = done[key]
    return base
