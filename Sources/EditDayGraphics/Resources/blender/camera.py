"""Cameras and camera moves for shot.py, which hands over its scene, subject and timing through `setup`."""
import bpy, math
from mathutils import Matrix


def setup(context):
    """Makes shot.py's names (s, v, ed, number, when, total, width, height, center, radius, corners, look) available here."""
    globals().update(context)


def look_at(position, target):
    m = (target - position).to_track_quat("-Z", "Y").to_matrix().to_4x4()
    m.translation = position
    return m


def fit(points, target, axes, lens):
    """Shortest distance from which every point is in frame, for all view directions in `axes`."""
    tv = 18 / lens / number("margin", 1.18)
    th = tv * width / height
    best = 0
    for axis in axes:
        q = look_at(target + axis, target).to_3x3()
        right, up = q.col[0], q.col[1]
        for p in points:
            d = p - target
            best = max(best, d.dot(axis) + max(abs(d.dot(right)) / th, abs(d.dot(up)) / tv))
    return best


def new_camera(name, lens=None):
    d = bpy.data.cameras.new(name)
    d.sensor_fit, d.sensor_height, d.sensor_width, d.lens = "VERTICAL", 36, 36, lens or number("lens", 60)
    o = bpy.data.objects.new(name, d)
    s.collection.objects.link(o)
    return o


def settle(camera, distance, reach):
    """Clipping and a gentle blur that leaves the whole subject sharp."""
    d = camera.data
    # A tight range: with a wide one the depth is too coarse, and surfaces close together (a screen under its glass) flicker.
    d.clip_start, d.clip_end = max(distance / 20, 1e-4), distance * 10 + radius * 10
    if v.get("dof", True) and look == "studio":
        f, blur = d.lens / 1000, 36 / 1920 * 1.5 / 1000
        near = max(distance - reach, distance * 0.1)
        d.dof.use_dof = True
        d.dof.focus_distance = distance
        d.dof.aperture_fstop = min(128, max(2.8, f * f * reach / (blur * near * max(distance - f, 1e-3))))


def file_camera(name):
    if name in (None, True, "file"):
        return s.camera or next((o for o in s.objects if o.type == "CAMERA"), None)
    o = s.objects.get(name) or next((o for o in s.objects if o.type == "CAMERA" and name.lower() in o.name.lower()), None)
    if o is None or o.type != "CAMERA":
        raise ed.fail("no camera named %r (cameras: %s)" % (name, ", ".join(o.name for o in s.objects if o.type == "CAMERA") or "none"))
    return o


class Base:
    """Where the camera starts: a direction around the subject, or one of the file's cameras."""

    def __init__(self, view, turns=(0,), points=None):
        self.zoom = float(view.get("zoom", v.get("zoom", 1)))
        named_camera = view.get("camera", v.get("camera"))
        self.pivot = center.copy()
        if named_camera and named_camera != "auto":
            self.source = file_camera(named_camera)
            if self.source is None:
                raise ed.fail("the file has no camera")
            self.matrix = self.source.matrix_world.copy()
            forward = -(self.matrix.to_3x3().col[2]).normalized()
            depth = (center - self.matrix.translation).dot(forward)
            self.distance = max(depth, radius * 0.2)
            self.pivot = self.matrix.translation + forward * self.distance
            self.matrix.translation += forward * self.distance * (1 - 1 / self.zoom)
            self.distance /= self.zoom
        else:
            self.source = None
            a, h = float(view.get("azimuth", v.get("azimuth", 30))), float(view.get("height", v.get("height", 18)))
            axes = [ed.direction(a + t, h) for t in turns]
            self.distance = fit(points or corners, self.pivot, axes, number("lens", 60)) / self.zoom
            axis = ed.direction(a, h)
            self.matrix = look_at(self.pivot + axis * self.distance, self.pivot)
            shift = self.matrix.to_3x3()
            self.matrix.translation += shift.col[0] * float(v.get("x", 0)) * self.distance * 18 / number("lens", 60) * width / height
            self.matrix.translation += shift.col[1] * float(v.get("y", 0)) * self.distance * 18 / number("lens", 60)

    def camera(self, name):
        if self.source:
            c = self.source.copy()
            c.data = self.source.data.copy()
            c.name = name
            c.animation_data_clear()
            c.constraints.clear()
            c.parent = None
            s.collection.objects.link(c)
        else:
            c = new_camera(name)
            settle(c, self.distance, radius)
        c.matrix_world = self.matrix
        return c

    def turned(self, degrees):
        m = Matrix.Translation(self.pivot) @ Matrix.Rotation(math.radians(degrees), 4, "Z") @ Matrix.Translation(-self.pivot)
        return m @ self.matrix

    def closer(self, factor):
        m = self.matrix.copy()
        m.translation = self.pivot + (m.translation - self.pivot) / factor
        return m

    def slid(self, x, y):
        m = self.matrix.copy()
        q = m.to_3x3()
        w = self.half_width()
        m.translation += q.col[0] * x * w + q.col[1] * y * w
        return m

    def half_width(self):
        """Half of what the picture shows across, at the subject."""
        if not self.source:
            return self.distance * 18 / number("lens", 60) * width / height
        d = self.source.data
        upright = d.sensor_fit == "VERTICAL" or (d.sensor_fit == "AUTO" and height > width)
        sensor = d.sensor_height if d.sensor_fit == "VERTICAL" else d.sensor_width
        half = d.ortho_scale / 2 if d.type == "ORTHO" else self.distance * sensor / 2 / d.lens
        return half * width / height if upright else half


def eased(t, soft=0.25):
    """Constant speed with a soft start and stop."""
    if soft <= 0:
        return t
    peak = 1 / (1 - soft)
    if t < soft:
        return peak * t * t / (2 * soft)
    if t > 1 - soft:
        return 1 - peak * (1 - t) ** 2 / (2 * soft)
    return peak * (t - soft / 2)


def keyed(o, matrix_at):
    """Keys `o` on every shot frame, without interpolation surprises."""
    o.rotation_mode = "QUATERNION"
    last = None
    for k in range(total):
        m = matrix_at(k)
        o.matrix_world = m
        q = m.to_quaternion()
        if last is not None and last.dot(q) < 0:
            q.negate()
        last = q
        o.rotation_quaternion = q
        o.keyframe_insert("location", frame=when(k))
        o.keyframe_insert("rotation_quaternion", frame=when(k))
        if any(abs(c - 1) > 1e-6 for c in m.to_scale()):
            o.keyframe_insert("scale", frame=when(k))


def progress(k):
    return k / max(1, total - 1)


def camera_move(kind, points=None):
    """Orbit, push or slide around the base view; `none` keeps the camera still."""
    if kind == "orbit":
        turn = number("turn", 40)
        full = abs(turn) >= 360 and abs(turn) % 360 == 0
        def at(k):  # a full turn loops: its last frame is one step before the first
            return turn * k / total if full else turn * (eased(progress(k)) - 0.5)
        base = Base({}, [at(k) for k in range(0, total, max(1, total // 24))] + [at(total - 1)], points)
        c = base.camera("EditDay camera")
        keyed(c, lambda k: base.turned(at(k)))
    elif kind == "push":
        amount = number("amount", 1.3)
        base = Base({}, points=points)
        c = base.camera("EditDay camera")
        c.data.clip_start /= max(1, amount)
        keyed(c, lambda k: base.closer(amount ** eased(progress(k))))
        # The blur stays with the subject as the camera moves in.
        if c.data.dof.use_dof and not base.source:
            for k in range(total):
                c.data.dof.focus_distance = base.distance / amount ** eased(progress(k))
                c.data.dof.keyframe_insert("focus_distance", frame=when(k))
    elif kind == "slide":
        amount, tilt = number("amount", 0.5), number("rise", 0)
        base = Base({}, points=points)
        c = base.camera("EditDay camera")
        keyed(c, lambda k: base.slid(amount * (eased(progress(k)) - 0.5), tilt * (eased(progress(k)) - 0.5)))
    else:
        base = Base({}, points=points)
        c = base.camera("EditDay camera")
    s.camera = c
    return base
