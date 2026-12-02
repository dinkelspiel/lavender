#version 450
// One instanced quad per primitive. Coordinates are logical px; push constants map them to clip space.
layout(location = 0) in vec4 i_rect;     // x, y, w, h
layout(location = 1) in vec4 i_color;    // premultiplied fill (or glyph tint)
layout(location = 2) in vec4 i_border;   // premultiplied border color
layout(location = 3) in vec4 i_radius;   // tl, tr, br, bl
layout(location = 4) in vec4 i_uv;       // glyph atlas uv0, uv1
layout(location = 5) in vec4 i_clip;     // x, y, w, h (logical)
layout(location = 6) in vec4 i_params;   // kind, border width, shadow blur, extra

layout(push_constant) uniform PC {
    vec2 viewport;      // logical size
    float scale;        // buffer scale
    float opacity;      // global opacity (popover fade)
    vec2 origin;        // global zoom origin (logical)
    float zoom;         // global zoom (popover scale-in)
    float _pad;
} pc;

layout(location = 0) out vec2 v_local;      // position relative to rect center (logical)
layout(location = 1) out vec2 v_half;
layout(location = 2) flat out vec4 v_color;
layout(location = 3) flat out vec4 v_border;
layout(location = 4) flat out vec4 v_radius;
layout(location = 5) out vec2 v_uv;
layout(location = 6) flat out vec4 v_clip;
layout(location = 7) flat out vec4 v_params;
layout(location = 8) out vec2 v_pos;        // logical position (pre-zoom) for clipping

void main() {
    const vec2 corners[6] = vec2[](vec2(0,0), vec2(1,0), vec2(0,1), vec2(1,0), vec2(1,1), vec2(0,1));
    vec2 c = corners[gl_VertexIndex];
    float kind = i_params.x;
    float pad = (kind == 2.0) ? i_params.z * 2.0 : 1.0;   // shadows need room for blur; others 1px AA margin
    vec2 p0 = i_rect.xy - vec2(pad);
    vec2 size = i_rect.zw + vec2(pad * 2.0);
    if (kind == 1.0 || kind == 3.0) { p0 = i_rect.xy; size = i_rect.zw; }
    vec2 pos = p0 + c * size;
    v_pos = pos;
    v_local = pos - (i_rect.xy + i_rect.zw * 0.5);
    v_half = i_rect.zw * 0.5;
    v_uv = mix(i_uv.xy, i_uv.zw, c);
    v_color = i_color;
    v_border = i_border;
    v_radius = i_radius;
    v_clip = i_clip;
    v_params = i_params;
    vec2 zp = pc.origin + (pos - pc.origin) * pc.zoom;
    vec2 ndc = zp / pc.viewport * 2.0 - 1.0;
    gl_Position = vec4(ndc, 0.0, 1.0);
}
