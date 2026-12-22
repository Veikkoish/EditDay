"""Runs an agent's script that builds or edits a one-off model, and saves the file. Only for files in a project's `blender/` folder."""
import bpy, os, importlib.util, sys
sys.dont_write_bytecode = True


def load(name):
    spec = importlib.util.spec_from_file_location("editday_" + name, os.path.join(os.path.dirname(os.path.abspath(__file__)), name + ".py"))
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


ed, studio = load("common"), load("studio")
j = ed.job()
ed.watch_parent()
if j["new"]:
    bpy.ops.wm.read_factory_settings(use_empty=True)
    s = bpy.context.scene
    s.render.fps, s.render.fps_base = round(j["fps"]), 1.0
    s.render.resolution_x, s.render.resolution_y = j["width"], j["height"]
    s.frame_start, s.frame_end = 0, max(1, j["total"]) - 1
s = bpy.context.scene
before = os.stat(j["output"]).st_mtime_ns if os.path.exists(j["output"]) else None
with open(j["script"]) as f:
    code = compile(f.read(), j["script"], "exec")
exec(code, {"__name__": "__main__", "__file__": j["script"], "bpy": bpy, "scene": s, "fps": j["fps"], "total": j["total"],
            "studio": studio, "material": studio.make_material})
solid = [o for o in s.objects if o.type in ed.SOLID]
if not solid:
    raise ed.fail("the script left no visible geometry in the scene")
if j["new"]:
    import math
    for o in solid:  # house default: smooth, with sharp edges from 30°
        if o.type == "MESH" and not o.data.has_custom_normals and not o.get("flat"):
            o.data.shade_smooth()
            o.data.set_sharp_from_angle(angle=math.radians(30))
s.frame_set(s.frame_start)
bpy.context.preferences.filepaths.save_version = 1
tmp = j["output"] + ".part.blend"
bpy.ops.wm.save_as_mainfile(filepath=tmp, copy=True, relative_remap=True)
if before != (os.stat(j["output"]).st_mtime_ns if os.path.exists(j["output"]) else None):
    os.remove(tmp)
    raise ed.fail("the file was saved by someone else meanwhile; nothing was changed, run it again")
if os.path.exists(j["output"]):
    os.replace(j["output"], j["output"] + "1")
os.replace(tmp, j["output"])
ed.finish(j, {"objects": len(s.objects), "polygons": sum(len(o.data.polygons) for o in solid if o.type == "MESH"),
              "frameStart": s.frame_start, "frameEnd": s.frame_end, "camera": s.camera.name if s.camera else None, "notes": []})
