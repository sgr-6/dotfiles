#version 440
// Bar music ribbon: three see-through white layers that swell with cava's
// 20 columns, drawn per pixel. Same maths as the old Canvas version.
// Rebuild after editing:  qsb-qt6 --qt6 -o ribbon.frag.qsb ribbon.frag
layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;
layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    vec2 size;      // item size in pixels
    float phase;    // time * 1.3, wrapped to [0, 2pi) on the CPU
    vec4 lv0;       // eased levels 0..1, columns 0-3
    vec4 lv1;
    vec4 lv2;
    vec4 lv3;
    vec4 lv4;       // columns 16-19
};

float level(int i) {
    int q = i / 4, r = i - q * 4;
    vec4 v = q == 0 ? lv0 : q == 1 ? lv1 : q == 2 ? lv2 : q == 3 ? lv3 : lv4;
    return v[r];
}

void main() {
    vec2 p = qt_TexCoord0 * size;
    float u = qt_TexCoord0.x;
    float mid = size.y * 0.5;
    float env = pow(sin(3.14159265 * u), 0.7);   // pinched ends
    float dy = abs(p.y - mid);
    float keep = 1.0;                            // 1 - alpha so far
    // back to front: wide and faint -> narrow and solid
    for (int k = 0; k < 3; k++) {
        float alpha = k == 0 ? 0.45 : k == 1 ? 0.65 : 1.0;
        float reach = k == 0 ? 1.0 : k == 1 ? 0.72 : 0.46;
        float ph = k == 0 ? 0.0 : k == 1 ? 2.1 : 4.2;
        float pos = clamp(u * 19.0 + sin(phase + ph + u * 3.0) * 0.5, 0.0, 19.0);
        int i0 = int(floor(pos));
        int i1 = min(19, i0 + 1);
        float lvl = mix(level(i0), level(i1), pos - float(i0));
        float a = min(mid - 0.5, (0.6 + lvl * (mid - 1.0) * reach * 1.5) * env);
        float f = a - dy;                        // >0 inside the layer
        float g = length(vec2(dFdx(f), dFdy(f)));
        float cov = clamp(f / max(g, 1e-4) + 0.5, 0.0, 1.0);
        keep *= 1.0 - alpha * cov;
    }
    fragColor = vec4(1.0 - keep) * qt_Opacity;   // premultiplied white
}
