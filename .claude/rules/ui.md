---
paths: src/lilac/**, src/shell/**
---
- Load the `shadcn-design` and `motion` skills before changing visuals or animations.
- Colours come only from `theme.*`, and sizes come from the Tailwind-scale constants in `theme.jai`.
- The shell's Wayland thread never blocks. Subprocesses and `/proc` and `/sys` reads go through `system/worker.jai`, and results come back through the wake pipe.
- Redraw only when `ui_needs_frame()` returns true. An idle shell requests no frame callbacks.
- Strings handed to Clay must outlive `Clay_EndLayout`, so use `tprint` or other temp storage within the frame.
