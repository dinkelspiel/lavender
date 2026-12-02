#version 450
layout(location = 0) in vec2 v_local;
layout(location = 1) in vec2 v_half;
layout(location = 2) flat in vec4 v_color;
layout(location = 3) flat in vec4 v_border;
layout(location = 4) flat in vec4 v_radius;
layout(location = 5) in vec2 v_uv;
layout(location = 6) flat in vec4 v_clip;
layout(location = 7) flat in vec4 v_params;
layout(location = 8) in vec2 v_pos;

layout(set = 0, binding = 0) uniform sampler2D atlas;
layout(set = 0, binding = 1) uniform sampler2D img;

layout(push_constant) uniform PC {
    vec2 viewport; float scale; float opacity; vec2 origin; float zoom; float _pad;
} pc;

layout(location = 0) out vec4 o_color;

// Signed distance to a rounded box with per-corner radii (tl, tr, br, bl).
float sd_round_box(vec2 p, vec2 b, vec4 r) {
    float rad = (p.x < 0.0) ? ((p.y < 0.0) ? r.x : r.w) : ((p.y < 0.0) ? r.y : r.z);
    rad = min(rad, min(b.x, b.y));
    vec2 q = abs(p) - b + vec2(rad);
    return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - rad;
}

void main() {
    // clip (logical px)
    if (v_pos.x < v_clip.x || v_pos.y < v_clip.y || v_pos.x > v_clip.x + v_clip.z || v_pos.y > v_clip.y + v_clip.w) discard;

    float kind = v_params.x;
    vec4 col;
    if (kind == 1.0) {
        float a = texture(atlas, v_uv).r;
        col = v_color * a;
    } else if (kind == 3.0) {
        // image (premultiplied RGBA) with rounded-corner mask; v_color = tint/opacity
        float aa = 0.5 / (pc.scale * pc.zoom);
        float d = sd_round_box(v_local, v_half, v_radius);
        float mask = clamp(0.5 - d / (2.0 * aa), 0.0, 1.0);
        col = texture(img, v_uv) * v_color * mask;
    } else if (kind == 2.0) {
        // soft shadow: blurred rounded box
        float blur = max(v_params.z, 0.5);
        float d = sd_round_box(v_local, v_half, v_radius);
        float a = 1.0 - smoothstep(-blur, blur, d);
        col = v_color * a;
    } else {
        float aa = 0.5 / (pc.scale * pc.zoom);
        float d = sd_round_box(v_local, v_half, v_radius);
        float outer = clamp(0.5 - d / (2.0 * aa), 0.0, 1.0);
        float bw = v_params.y;
        if (bw > 0.0) {
            float di = d + bw;
            float inner = clamp(0.5 - di / (2.0 * aa), 0.0, 1.0);
            col = v_color * inner + v_border * (outer - inner);
        } else {
            col = v_color * outer;
        }
    }
    o_color = col * pc.opacity;
}
