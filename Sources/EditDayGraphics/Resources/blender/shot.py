"""Renders one EditDay shot, or a set of still views, from a working copy. Never saves the file it opened."""
import bpy, math, os, importlib.util, sys, time
from fractions import Fraction
from mathutils import Matrix, Vector
sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))


def load(name):
    spec = importlib.util.spec_from_file_location("editday_" + name, os.path.join(HERE, name + ".py"))
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


ed, studio = load("common"), load("studio")
j = ed.job()
ed.watch_parent()
v = j.get("values", {})
s = ed.pick_scene(j.get("scene"))
r = s.render
notes = []
total, fps, width, height = j["total"], j["fps"], j["width"], j["height"]
shot, stills = j["shot"], j.get("views")
AS_FILE = shot == "file"
play = bool(v.get("play", AS_FILE))


def number(name, default):
    return float(v.get(name, default))


# MARK: Time

def frame_map():
    """Plays the file's animation by time: 24 fps footage must not run 25 % faster at 30."""
    source = r.fps / r.fps_base
    start = number("from", s.frame_start)
    if not play or stills:
        return 1.0, 0
    ratio = min(Fraction(source * number("speed", 1) / fps).limit_denominator(900), Fraction(900))
    while ratio.numerator > 900:
        ratio = ratio.limit_denominator(max(1, ratio.denominator // 2))
    return ratio, math.ceil(start / float(ratio))


still_frame = number("frame", s.frame_current)
ratio, offset = frame_map()


def when(k):
    """Where shot frame `k` sits on the animation curves."""
    return (k + offset) * float(ratio)


def hold(frame):
    """Stops the file's own animation in the pose of `frame`."""
    s.frame_set(int(frame), subframe=frame - int(frame))
    groups = (bpy.data.objects, bpy.data.meshes, bpy.data.shape_keys, bpy.data.materials, bpy.data.cameras, bpy.data.lights,
              bpy.data.curves, bpy.data.worlds, bpy.data.node_groups, bpy.data.armatures)
    for group in groups:
        for x in group:
            trees = [x] + ([x.node_tree] if getattr(x, "node_tree", None) else [])
            for t in trees:
                d = getattr(t, "animation_data", None)
                if d:
                    d.action = None
                    for track in d.nla_tracks:
                        track.mute = True
                if isinstance(t, bpy.types.NodeTree):
                    hold_movies(t, frame)


def hold_movies(tree, frame):
    """A movie on a screen stops too: textures follow the scene's frame number by themselves."""
    for n in tree.nodes:
        image, user = getattr(n, "image", None), getattr(n, "image_user", None)
        if image is None or user is None or image.source not in {"MOVIE", "SEQUENCE"}:
            continue
        length = max(1, user.frame_duration)
        at = int(frame) - user.frame_start
        at = at % length if user.use_cyclic else min(max(at, 0), length - 1)
        if image.source == "MOVIE":
            at = min(at, max(1, image.frame_duration) - 1)
        # Renders ignore `use_auto_refresh`: one frame long and long past its start, it stays where the offset puts it.
        user.frame_offset += at
        user.frame_start, user.frame_duration, user.use_cyclic = -100000, 1, False


if not play:
    hold(still_frame)
else:
    s.frame_set(int(number("from", s.frame_start)))

# MARK: Subject

items = ed.drawn(s)
if not AS_FILE:  # Objects switched off in the viewport are usually old copies and references: leave them out.
    seen = {i.name for i in items} | {i.source for i in items}
    unseen = [o for o in s.objects if o.type in ed.SOLID and o.name not in seen and not o.hide_render and ed.off_in_viewport(s, o)]
    for o in unseen:
        o.hide_render = True
    if unseen:
        notes.append("left out %d objects that are hidden in Blender (%s)" % (len(unseen), ", ".join(o.name for o in unseen[:3])))
wanted = ed.named(s, j["subject"]) if j.get("subject") else None
floor = ed.floors(items) - (wanted or set())  # what was asked for is no backdrop
if v.get("hide"):
    for name in ed.named(s, v["hide"]):
        s.objects[name].hide_render = True
        items = [i for i in items if i.name != name]
if v.get("only") and wanted:
    for i in items:
        if i.name not in wanted:
            s.objects[i.name].hide_render = True
subject = [i for i in items if (i.name in wanted if wanted is not None else i.name not in floor)]
if not subject:
    raise ed.fail("nothing to show: the subject has no visible geometry")
stage = v.get("floor", "keep" if AS_FILE else "auto")
if stage != "keep":
    gone = [n for n in sorted(floor) if stage == "hide" or j["background"] == "transparent" or ed.plain(s.objects[n])]
    for name in gone:
        s.objects[name].hide_render = True
    if gone:
        notes.append("hid the floor (%s)" % ", ".join(gone[:3]))
corners = [c for i in subject for c in i.corners]
lo, hi = ed.box(corners)
center, radius = (lo + hi) / 2, max((hi - lo).length / 2, 1e-6)
parts = sorted({i.name for i in subject})

if v.get("materials") == "house":
    studio.house_materials([s.objects[n] for n in parts])
elif isinstance(v.get("materials"), dict):  # by material name first, then by object
    slots = [(o, slot) for o in s.objects for slot in o.material_slots if slot.material]
    for name, look in v["materials"].items():
        material = studio.make_material(look)
        low = name.lower()
        hit = [slot for o, slot in slots if slot.material.name.lower() == low] or [slot for o, slot in slots if low in slot.material.name.lower()]
        if hit:
            for slot in hit:
                slot.material = material
        else:
            for n in ed.named(s, [name]):
                o = s.objects[n]
                if o.type in ed.SOLID:
                    if o.data.users > 1 or o.data.library:
                        o.data = o.data.copy()
                    o.data.materials.clear()
                    o.data.materials.append(material)
if j["look"] == "studio" and all(studio.bare(slot.material) for n in parts for slot in s.objects[n].material_slots):
    clay = studio.make_material("clay")
    for n in parts:
        o = s.objects[n]
        if o.type in ed.SOLID and hasattr(o.data, "materials"):
            if not o.material_slots:
                o.data.materials.append(clay)
            for slot in o.material_slots:
                slot.material = clay
    notes.append("the file has no materials; shown in clay")

# MARK: Camera

camera = load("camera")
camera.setup({"s": s, "v": v, "ed": ed, "number": number, "when": when, "total": total, "width": width, "height": height,
              "center": center, "radius": radius, "corners": corners, "look": j["look"]})
Base, camera_move, file_camera, eased, keyed = camera.Base, camera.camera_move, camera.file_camera, camera.eased, camera.keyed

# MARK: Shots

moves = load("moves") if shot in ("explode", "buildup") else None
if stills:
    base = None
    s.timeline_markers.clear()
    for k, view in enumerate(stills):
        b = Base(view)
        c = b.camera("EditDay view %d" % k)
        s.timeline_markers.new("view %d" % k, frame=k).camera = c
        base = base or b
        if k == 0:
            s.camera = c
elif shot in ("orbit", "push", "slide"):
    base = camera_move(shot)
elif shot == "file":
    s.timeline_markers.clear() if v.get("camera") else None
    if v.get("camera") == "auto" or not file_camera(None):
        base = camera_move(v.get("move", "orbit"))
        notes.append("used a new camera" if v.get("camera") == "auto" else "the file has no camera; used a new one")
    else:
        base = Base({"camera": v.get("camera", True)})
        s.camera = base.source
elif shot in ("explode", "buildup"):
    context = {k: x for k, x in globals().items() if not k.startswith("__")}
    base = moves.explode(context) if shot == "explode" else moves.buildup(context)
elif shot == "custom":
    base = camera_move(v.get("move", "none"))
    script = j["script"]
    with open(script) as f:
        code = compile(f.read(), script, "exec")
    exec(code, {"__name__": "editday_custom", "bpy": bpy, "scene": s, "camera": s.camera, "total": total, "fps": fps, "when": when,
                "values": v, "center": center, "radius": radius, "parts": parts, "eased": eased, "Vector": Vector, "Matrix": Matrix,
                "math": math, "studio": studio, "keyed": keyed, "base": base})
else:
    raise ed.fail("unknown shot %r" % shot)

# MARK: Look

transparent = j["background"] == "transparent"
own_lights = [o for o in s.objects if o.type == "LIGHT" and not o.hide_render and not ed.hidden_by_collection(s, o)]
power = number("light", 1)


def dress(reflections=studio.REFLECTIONS, strength=1.0, new_lights=False):
    if j["look"] == "studio":
        if j["background"] != "file":
            studio.world(s, transparent, reflections * number("reflections", 1))
        studio.color(s)
    elif transparent:
        r.film_transparent = True
    if j["look"] == "studio" and own_lights and not new_lights and v.get("lights") != "studio":
        studio.soften(s, radius, power * strength)
    elif new_lights or v.get("lights") == "studio" or not own_lights:
        for o in own_lights:
            o.hide_render = True
        view = (base.matrix.translation - base.pivot).normalized()
        studio.lights(s, base.pivot, radius, view, power * strength)
        note = "the file has no lights; added soft studio lights"
        if not own_lights and note not in notes:
            notes.append(note)


# MARK: Output

def output():
    r.resolution_x, r.resolution_y, r.resolution_percentage = width, height, 100
    r.pixel_aspect_x = r.pixel_aspect_y = 1
    r.fps, r.fps_base = (int(fps), 1.0) if float(fps).is_integer() else (round(fps), round(fps) / fps)
    r.use_border = r.use_multiview = r.use_stamp = r.use_sequencer = False
    r.use_compositing = bool(v.get("compositor", False))
    r.use_placeholder, r.use_overwrite = False, False  # finished frames are kept when a render resumes
    r.use_file_extension = True
    if not AS_FILE:
        r.use_motion_blur = False
    r.use_single_layer = True
    if ratio != 1.0:
        r.frame_map_old, r.frame_map_new = ratio.numerator, ratio.denominator
    im = r.image_settings
    im.media_type = "IMAGE"
    im.file_format, im.color_mode, im.color_depth, im.compression = "PNG", "RGBA" if transparent else "RGB", "8", 15
    engine = j.get("engine", "eevee")
    if engine == "clay":
        r.engine = "BLENDER_WORKBENCH"
        sh = s.display.shading
        sh.light, sh.color_type, sh.single_color, sh.show_cavity, sh.show_shadows = "STUDIO", "SINGLE", (0.72, 0.71, 0.69), True, True
        sh.background_type = "WORLD"
        s.world = s.world or bpy.data.worlds.new("EditDay")
        s.view_settings.look = "None"
        s.view_settings.view_transform = "Standard"
        s.world.color = (0.02, 0.02, 0.022)
    elif engine == "cycles":
        r.engine = "CYCLES"
        # Factory settings leave the GPU off.
        prefs = bpy.context.preferences.addons["cycles"].preferences
        prefs.compute_device_type = "METAL"
        prefs.get_devices()
        for d in prefs.devices:
            d.use = d.type == "METAL"
        s.cycles.device, s.cycles.samples, s.cycles.use_adaptive_sampling, s.cycles.use_denoising = "GPU", j["samples"], True, True
    else:
        r.engine = "BLENDER_EEVEE"
        s.eevee.taa_render_samples = j["samples"]
        s.eevee.use_raytracing = True
        s.eevee.ray_tracing_options.resolution_scale = "2"


def render(first, last, step, prefix):
    s.frame_start, s.frame_end, s.frame_step = first, last, step
    r.filepath = os.path.join(j["frames"], prefix)
    bpy.ops.render.render(animation=True)


times, clock = [], [time.time()]


def wrote(*_):
    now = time.time()
    times.append(round(now - clock[0], 3))
    clock[0] = now
    ed.say("frame", s.frame_current - offset, times[-1])


bpy.app.handlers.render_write.append(wrote)
output()
s.frame_set(offset)
if j.get("lightOptions"):
    # One view under several lights, for choosing.
    options = [("as set", {}), ("light=1.7", {"strength": 1.7}), ("light=0.55", {"strength": 0.55}), ("reflections=2", {"reflections": 0.56}),
               ("reflections=0.4 light=1.3", {"reflections": 0.112, "strength": 1.3}), ("lights=studio", {"new_lights": True})]
    saved = [(o, o.data.copy()) for o in own_lights]
    for k, (name, option) in enumerate(options):
        for o, data in saved:
            o.data, o.hide_render = data.copy(), False
        for o in [o for o in s.objects if o.name.startswith("EditDay ") and o.type == "LIGHT"]:
            bpy.data.objects.remove(o)
        dress(**option)
        s.timeline_markers.clear()
        s.timeline_markers.new("view", frame=k).camera = s.camera
        render(k, k, 1, "f_")
    names = [n for n, _ in options]
else:
    dress()
    names = [view.get("name", "") for view in stills] if stills else []
    if stills:
        render(0, len(stills) - 1, 1, "f_")
    else:
        render(j["first"] + offset, j["last"] - 1 + offset, j["step"], "f_")
ed.finish(j, {"offset": offset, "times": times, "notes": notes, "names": names, "subject": parts[:40],
              "floors": sorted(floor), "radius": radius, "distance": base.distance if base else 0})
