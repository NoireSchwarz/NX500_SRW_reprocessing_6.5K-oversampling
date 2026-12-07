#version 100
precision mediump float;
uniform mediump sampler2D feature;
uniform mediump sampler2D weights;
uniform mediump sampler2D parameters;

vec4 byteValue(vec4 packedValue) {
    return floor(packedValue * 255.0 + 0.5);
}

vec4 signedByte(vec4 packedValue) {
    return (byteValue(packedValue) - 128.0) * 0.0078125;
}

vec4 parameter(float group, float row) {
    float u = (group + 0.5) / PARAM_W;
    vec4 high = signedByte(texture2D(parameters, vec2(u, (row + 0.5) / 8.0)));
    vec4 low = byteValue(texture2D(parameters, vec2(u, (row + 1.5) / 8.0)));
    return high + low * 0.000030517578125;
}

vec4 activationAt(float x, float y, float group) {
    vec2 uv = vec2(x + group * W + 0.5, y + 0.5) / vec2(ATLAS_W, ATLAS_H);
    return signedByte(texture2D(feature, uv));
}

vec4 weightAt(float x, float y) {
    return signedByte(texture2D(weights, vec2(x + 0.5, y + 0.5) / vec2(WEIGHT_W, WEIGHT_H)));
}

void main() {
    vec2 texel = floor(gl_FragCoord.xy);
    float group = floor(texel.x / W);
    float x = texel.x - group * W;
    float y = texel.y;
    vec4 sum = vec4(0.0);

#if DEPTHWISE
    for (int row = 0; row < 3; ++row) {
        for (int column = 0; column < 3; ++column) {
            float sx = x + float(column) - 1.0;
            float sy = y + float(row) - 1.0;
            if (sx >= 0.0 && sx < W && sy >= 0.0 && sy < H) {
                sum += activationAt(sx, sy, group) * weightAt(group, float(row * 3 + column));
            }
        }
    }
#else
    float channel = group * 4.0;
    for (int i = 0; i < IN_GROUPS; ++i) {
        float j = float(i);
        vec4 inputValues = activationAt(x, y, j);
        sum += vec4(dot(inputValues, weightAt(j, channel)),
                    dot(inputValues, weightAt(j, channel + 1.0)),
                    dot(inputValues, weightAt(j, channel + 2.0)),
                    dot(inputValues, weightAt(j, channel + 3.0)));
    }
#endif

    sum += parameter(group, 0.0) * BIAS_SCALE;
    vec4 gain = parameter(group, 2.0) * GAIN_SCALE;
    vec4 negative = parameter(group, 4.0) * NEG_SCALE;
    vec4 codes = max(sum, 0.0) * gain + min(sum, 0.0) * negative;
    vec4 quantized = clamp(floor(codes + 0.5), -127.0, 127.0);
    gl_FragColor = (quantized + 128.0) / 255.0;
}
