"""The house look: soft studio reflections, near-black background, AgX. Everything changes in memory only."""
import bpy, os, re
from mathutils import Vector

BACKDROP = (0.018, 0.019, 0.021, 1)
REFLECTIONS = 0.28
HEX = re.compile("#[0-9a-f]{6}")

METALS = {"copper": (0.80, 0.42, 0.26), "steel": (0.62, 0.62, 0.63), "aluminum": (0.72, 0.72, 0.73), "gold": (0.83, 0.61, 0.27),
          "brass": (0.72, 0.58, 0.30), "titanium": (0.52, 0.50, 0.48), "chrome": (0.80, 0.80, 0.81), "graphite": (0.13, 0.13, 0.14)}
PLASTICS = {"white": (0.80, 0.79, 0.77), "black": (0.025, 0.025, 0.027), "gray": (0.32, 0.32, 0.33), "clay": (0.55, 0.54, 0.52),
            "red": (0.55, 0.05, 0.04), "blue": (0.05, 0.14, 0.45), "green": (0.05, 0.28, 0.12), "orange": (0.75, 0.25, 0.04)}


def principled(material):
    tree = material.node_tree
    return next((n for n in tree.nodes if n.type == "BSDF_PRINCIPLED"), None) if tree else None


def put(node, name, value):
    """Sets an input, cutting whatever texture drove it."""
    socket = node.inputs.get(name)
    if socket is None:
        return
    for link in list(socket.links):
        node.id_data.links.remove(link)
    socket.default_value = value


def make_material(name):
    """`copper`, `white`, `glass`, `#c87533`…"""
    key = "EditDay " + name
    if key in bpy.data.materials:
        return bpy.data.materials[key]
    low = name.lower().replace("aluminium", "aluminum")
    for prefix in ("plastic ", "plastic-"):
        low = low.removeprefix(prefix)
    m = bpy.data.materials.new(key)
    if m.node_tree is None:
        m.use_nodes = True
    p = principled(m)
    if low in METALS:
        put(p, "Base Color", (*METALS[low], 1)); put(p, "Metallic", 0.9); put(p, "Roughness", 0.2 if low == "chrome" else 0.33)
    elif low == "glass":
        put(p, "Base Color", (0.95, 0.97, 1, 1)); put(p, "Roughness", 0.05); put(p, "Transmission Weight", 1.0); put(p, "IOR", 1.45)
        m.use_raytrace_refraction = True
    elif low in PLASTICS or HEX.fullmatch(low):
        if low.startswith("#"):
            v = [int(low[i:i + 2], 16) / 255 for i in (1, 3, 5)]
            color = [c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4 for c in v]
        else:
            color = PLASTICS[low]
        put(p, "Base Color", (*color, 1)); put(p, "Metallic", 0.0); put(p, "Roughness", 0.36)
        put(p, "Coat Weight", 0.25); put(p, "Coat Roughness", 0.12)
    else:
        print("EDITDAY error unknown material %r (use %s, glass or #rrggbb)" % (name, ", ".join([*METALS, *PLASTICS])), flush=True)
        raise SystemExit(1)
    return m


def bare(material):
    """Never set up: no nodes to speak of, or the untouched default."""
    p = principled(material) if material else None
    if p is None:
        return material is None or material.node_tree is None or len(material.node_tree.nodes) <= 1
    if any(i.is_linked for i in p.inputs) or p.inputs["Metallic"].default_value > 0:
        return False
    return all(abs(a - 0.8) < 0.002 for a in p.inputs["Base Color"].default_value[:3])


def house_materials(objects):
    """Settles plastics and metals to the house values and keeps their colors."""
    done = set()
    for o in objects:
        for slot in o.material_slots:
            m = slot.material
            if m is None or m.name in done or m.library:
                continue
            done.add(m.name)
            p = principled(m)
            if p is None or p.inputs["Transmission Weight"].default_value > 0.2 or p.inputs["Emission Strength"].default_value > 0 \
                    or p.inputs["Alpha"].default_value < 1 or p.inputs["Alpha"].is_linked:
                continue
            low = m.name.lower()
            metal = p.inputs["Metallic"].default_value >= 0.5 and "plastic" not in low
            if metal:
                put(p, "Metallic", 0.9); put(p, "Roughness", 0.33)
            else:
                put(p, "Metallic", 0.0)
                if not p.inputs["Roughness"].is_linked:
                    p.inputs["Roughness"].default_value = min(0.42, max(0.3, p.inputs["Roughness"].default_value))
                put(p, "Coat Weight", 0.25); put(p, "Coat Roughness", 0.12)


def world(scene, transparent, reflections=REFLECTIONS, backdrop=BACKDROP):
    w = bpy.data.worlds.new("EditDay studio")
    if w.node_tree is None:
        w.use_nodes = True
    scene.world = w
    w.sun_threshold = 0  # else the HDRI is turned into a sun with a hard, blocky shadow
    w.use_sun_shadow = False
    t = w.node_tree
    t.nodes.clear()
    add = t.nodes.new
    env, lit, seen = add("ShaderNodeTexEnvironment"), add("ShaderNodeBackground"), add("ShaderNodeBackground")
    ray, mix, out = add("ShaderNodeLightPath"), add("ShaderNodeMixShader"), add("ShaderNodeOutputWorld")
    env.image = bpy.data.images.load(os.path.join(bpy.utils.system_resource("DATAFILES"), "studiolights", "world", "studio.exr"), check_existing=True)
    lit.inputs[1].default_value = reflections
    seen.inputs[0].default_value = backdrop
    t.links.new(env.outputs[0], lit.inputs[0])
    t.links.new(ray.outputs["Is Camera Ray"], mix.inputs[0])
    t.links.new(lit.outputs[0], mix.inputs[1])
    t.links.new(seen.outputs[0], mix.inputs[2])
    t.links.new(mix.outputs[0], out.inputs[0])
    scene.render.film_transparent = transparent


def area_light(scene, name, position, target, size, power, color=(1, 1, 1)):
    d = bpy.data.lights.new(name, "AREA")
    d.shape = "DISK"
    d.size, d.energy, d.color = size, power, color
    o = bpy.data.objects.new(name, d)
    scene.collection.objects.link(o)
    o.location = position
    o.rotation_euler = (target - position).to_track_quat("-Z", "Y").to_euler()
    o.visible_camera = False
    return o


def lights(scene, center, radius, view, power=1.0):
    """Key, fill and rim, placed around the first camera view so the front of the subject is lit."""
    made = []
    flat = Vector((view.x, view.y, 0))
    flat = flat.normalized() if flat.length > 1e-6 else Vector((0, -1, 0))
    right = Vector((-flat.y, flat.x, 0))
    up = Vector((0, 0, 1))
    k = radius * radius * power
    for name, spot, size, watts in (
        ("EditDay key", flat * 2.0 - right * 2.0 + up * 2.2, 1.9, 110),
        ("EditDay fill", flat * 2.2 + right * 2.4 + up * 0.8, 2.4, 38),
        ("EditDay rim", -flat * 2.4 + right * 0.8 + up * 2.4, 1.6, 120),
    ):
        made.append(area_light(scene, name, center + spot * radius, center, size * radius, watts * k))
    return made


def soften(scene, radius, power=1.0):
    """The file's own lights, at least as large as the studio's."""
    for o in scene.objects:
        if o.type != "LIGHT" or o.hide_render or o.name.startswith("EditDay "):
            continue
        if o.data.users > 1:
            o.data = o.data.copy()
        if o.data.type == "AREA":
            o.data.size = max(o.data.size, 1.75 * radius)
            if o.data.shape in {"RECTANGLE", "ELLIPSE"}:
                o.data.size_y = max(o.data.size_y, 1.75 * radius)
        elif o.data.type in {"POINT", "SPOT"}:
            o.data.shadow_soft_size = max(o.data.shadow_soft_size, 0.5 * radius)
        o.data.energy *= 1.36 * power


def color(scene):
    v = scene.view_settings
    v.view_transform = "AgX"
    v.look = "AgX - Medium High Contrast"
