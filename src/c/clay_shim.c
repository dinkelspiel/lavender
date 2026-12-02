// Pointer-only wrappers around Clay so Jai never passes/returns C structs by value across the FFI.
#include "../../vendor/clay/clay.h"
#include <stdlib.h>

typedef void (*lil_measure_fn)(const char *chars, int len, const Clay_TextElementConfig *cfg, float *out_w, float *out_h, void *ud);
static lil_measure_fn g_measure;
static void *g_measure_ud;

static Clay_Dimensions measure_tramp(Clay_StringSlice text, Clay_TextElementConfig *cfg, void *ud) {
    float w = 0, h = 0;
    if (g_measure) g_measure(text.chars, text.length, cfg, &w, &h, g_measure_ud);
    return (Clay_Dimensions){ w, h };
}

static void error_tramp(Clay_ErrorData e) {
    (void)e; // errors are surfaced via lil_last_error
}

Clay_Context *lil_clay_init(void *memory, size_t size, float w, float h) {
    Clay_Arena arena = Clay_CreateArenaWithCapacityAndMemory(size, memory);
    Clay_Context *ctx = Clay_Initialize(arena, (Clay_Dimensions){ w, h }, (Clay_ErrorHandler){ error_tramp, 0 });
    Clay_SetMeasureTextFunction(measure_tramp, 0);
    return ctx;
}
uint32_t lil_clay_min_memory(void) { return Clay_MinMemorySize(); }
void lil_clay_set_measure(lil_measure_fn fn, void *ud) { g_measure = fn; g_measure_ud = ud; }
void lil_clay_set_context(Clay_Context *ctx) { Clay_SetCurrentContext(ctx); Clay_SetMeasureTextFunction(measure_tramp, 0); }
void lil_clay_set_dimensions(float w, float h) { Clay_SetLayoutDimensions((Clay_Dimensions){ w, h }); }
void lil_clay_set_pointer(float x, float y, bool down) { Clay_SetPointerState((Clay_Vector2){ x, y }, down); }
void lil_clay_update_scroll(bool drag, float dx, float dy, float dt) { Clay_UpdateScrollContainers(drag, (Clay_Vector2){ dx, dy }, dt); }
void lil_clay_begin(void) { Clay_BeginLayout(); }
void lil_clay_end(Clay_RenderCommandArray *out) { *out = Clay_EndLayout(); }
void lil_clay_open(const Clay_ElementDeclaration *decl) { Clay__OpenElement(); Clay__ConfigureOpenElement(*decl); }
void lil_clay_close(void) { Clay__CloseElement(); }
void lil_clay_text(const char *chars, int len, const Clay_TextElementConfig *cfg) {
    Clay_String s = { .isStaticallyAllocated = false, .length = len, .chars = chars };
    Clay__OpenTextElement(s, Clay__StoreTextElementConfig(*cfg));
}
void lil_clay_hash(const char *chars, int len, uint32_t offset, Clay_ElementId *out) {
    Clay_String s = { .isStaticallyAllocated = false, .length = len, .chars = chars };
    *out = Clay__HashString(s, offset, 0);
}
bool lil_clay_pointer_over(const Clay_ElementId *id) { return Clay_PointerOver(*id); }
bool lil_clay_element_box(const Clay_ElementId *id, Clay_BoundingBox *out) {
    Clay_ElementData d = Clay_GetElementData(*id);
    *out = d.boundingBox;
    return d.found;
}
void lil_clay_scroll_offset(const Clay_ElementId *id, float *x, float *y) {
    Clay_ScrollContainerData d = Clay_GetScrollContainerData(*id);
    if (d.found && d.scrollPosition) { *x = d.scrollPosition->x; *y = d.scrollPosition->y; } else { *x = 0; *y = 0; }
}
