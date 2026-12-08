# XZ Embedded

Streaming .xz decoder used to unpack `.tar.xz` tool downloads. Zig's own xz reader keeps a whole
xz block in memory, and publishers such as Blender and LLVM ship one block of several GB.

- Source: https://github.com/tukaani-project/xz-embedded, tag `v2024-12-30`
  (archive sha256 `ee12fa8c49c9c0ef4a144af4234d2530d786c1ce14247a7d5fc92a946628977d`)
- Files copied unchanged from `linux/include/linux/`, `linux/lib/xz/` and `userspace/`.
- License: 0BSD (see COPYING).
