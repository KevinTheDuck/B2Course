"""Renders one small frame with Cycles on the CPU (no GPU or display needed) and writes it to
the path after "--".

usage: blender -b --factory-startup -P blender_render.py -- out.png
"""
import os
import sys

import bpy

out = sys.argv[sys.argv.index("--") + 1]
scene = bpy.context.scene
scene.render.engine = "CYCLES"
scene.cycles.device = "CPU"
scene.cycles.samples = 4
scene.render.resolution_x = 64
scene.render.resolution_y = 64
scene.render.resolution_percentage = 100
scene.render.image_settings.file_format = "PNG"
scene.render.filepath = os.path.abspath(out)
bpy.ops.render.render(write_still=True)
size = os.path.getsize(scene.render.filepath)
print(f"rendered {scene.render.filepath} ({size} bytes)")
if size == 0:
    sys.exit(1)
