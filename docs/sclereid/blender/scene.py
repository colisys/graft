"""Shared deterministic Blender scene; GUI smoke is not a frame-rate benchmark."""

import os
import time
from pathlib import Path

import bpy
from mathutils import Quaternion

mode = os.environ["BENCH_MODE"]
output = Path(os.environ["BENCH_OUTPUT"])
scene = bpy.context.scene
bpy.ops.object.select_all(action="SELECT")
bpy.ops.object.delete(use_global=False)
material = bpy.data.materials.new("Red")
material.diffuse_color = (0.58, 0.10, 0.07, 1)
for y in (-0.6, 0, 0.6):
    for x in (-0.6, 0, 0.6):
        bpy.ops.mesh.primitive_uv_sphere_add(
            segments=24, ring_count=16, radius=0.28, location=(x, y, 0)
        )
        sphere = bpy.context.object
        sphere.data.materials.append(material)
        for face in sphere.data.polygons:
            face.use_smooth = True
bpy.ops.object.select_all(action="DESELECT")
assert sum(o.type == "MESH" for o in scene.objects) == 9
print(f"SCENE_READY version={bpy.app.version_string} mode={mode} spheres=9", flush=True)
if mode == "cpu":
    bpy.ops.object.camera_add(location=(0, 0, 4))
    scene.camera = bpy.context.object
    scene.camera.data.type = "ORTHO"
    scene.camera.data.ortho_scale = 2.1
    bpy.ops.object.light_add(type="AREA", location=(-1, 1, 3))
    bpy.context.object.data.energy = 200
    bpy.context.object.data.shape = "DISK"
    bpy.context.object.data.size = 2
    scene.render.engine = "CYCLES"
    scene.cycles.device = "CPU"
    scene.cycles.samples = 8
    scene.cycles.use_denoising = False
    scene.render.resolution_x = scene.render.resolution_y = 256
    scene.render.resolution_percentage = 100
    scene.render.image_settings.file_format = "PNG"
    scene.render.filepath = str(output)
    start = time.perf_counter()
    bpy.ops.render.render(write_still=True)
    assert output.stat().st_size > 0
    print(f"CPU_RENDER_DONE seconds={time.perf_counter() - start:.3f}", flush=True)
elif mode == "gui":
    import gpu

    scene.render.engine = "BLENDER_WORKBENCH"
    area = next(a for a in bpy.context.screen.areas if a.type == "VIEW_3D")
    view = area.spaces.active
    view.shading.type = "SOLID"
    view.shading.light = "STUDIO"
    view.shading.color_type = "MATERIAL"
    view.overlay.show_overlays = False
    view.region_3d.view_location = (0, 0, 0)
    view.region_3d.view_rotation = Quaternion((1, 0, 0, 0))
    view.region_3d.view_perspective = "ORTHO"
    view.region_3d.view_distance = 2.8
    area.tag_redraw()
    draws = []

    def on_draw():
        if not draws:
            print(
                "VIEWPORT_DRAW",
                gpu.platform.backend_type_get(),
                gpu.platform.vendor_get(),
                gpu.platform.renderer_get(),
                gpu.platform.version_get(),
                flush=True,
            )
            draws.append(True)

    handle = bpy.types.SpaceView3D.draw_handler_add(on_draw, (), "WINDOW", "POST_PIXEL")

    def finish():
        if not draws:
            area.tag_redraw()
            return 0.5
        bpy.types.SpaceView3D.draw_handler_remove(handle, "WINDOW")
        result = bpy.ops.screen.screenshot(filepath=str(output))
        print(f"GUI_CAPTURE {result} bytes={output.stat().st_size}", flush=True)
        if os.environ.get("BENCH_EXTERNAL_CAPTURE") == "1":
            # Keep the real X11 window mapped for an independent XWD readback.
            area.tag_redraw()
            print("XWD_CAPTURE_READY", flush=True)
            return None
        bpy.ops.wm.quit_blender()
        return None

    bpy.app.timers.register(finish, first_interval=3.0)
else:
    raise ValueError(mode)
