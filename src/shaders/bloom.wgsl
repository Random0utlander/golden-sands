
@group(0) @binding(0)
var source_texture: texture_2d<f32>;

struct VertexOutput {
    @builtin(position) position: vec4<f32>,
};

@vertex
fn vs_main(
    @builtin(vertex_index) vertex_index: u32
) -> VertexOutput {

    let positions = array<vec2<f32>, 3>(
        vec2<f32>(-1.0, -1.0),
        vec2<f32>( 3.0, -1.0),
        vec2<f32>(-1.0,  3.0)
    );

    var out: VertexOutput;
    out.position = vec4<f32>(
        positions[vertex_index],
        0.0,
        1.0
    );

    return out;
}

// ------------------------------------------------
// 1. BRIGHT-PASS EXTRACTION
// ------------------------------------------------

@fragment
fn fs_extract(
    in: VertexOutput
) -> @location(0) vec4<f32> {

    let source_size = textureDimensions(source_texture);
    let bloom_pixel = vec2<u32>(in.position.xy);

    let base = bloom_pixel * 2u;
    let maximum = source_size - vec2<u32>(1u);

    // Average four HDR pixels to downsample.
    let p0 = textureLoad(source_texture, min(base, maximum), 0).rgb;
    let p1 = textureLoad(source_texture, min(base + vec2<u32>(1u, 0u), maximum), 0).rgb;
    let p2 = textureLoad(source_texture, min(base + vec2<u32>(0u, 1u), maximum), 0).rgb;
    let p3 = textureLoad(source_texture, min(base + vec2<u32>(1u, 1u), maximum), 0).rgb;

    let color = (p0 + p1 + p2 + p3) * 0.25;

    // Extract bright areas.
    let brightness = max(color.r, max(color.g, color.b));

    let threshold = 0.75;
    let contribution = max(brightness - threshold, 0.0)
        / max(brightness, 0.0001);

    return vec4<f32>(color * contribution, 1.0);
}

// ------------------------------------------------
// 2. HORIZONTAL GAUSSIAN BLUR
// ------------------------------------------------

@fragment
fn fs_blur_h(
    in: VertexOutput
) -> @location(0) vec4<f32> {

    let size = textureDimensions(source_texture);
    let pixel = vec2<i32>(in.position.xy);
    let maximum = vec2<i32>(size) - vec2<i32>(1);

    let weights = array<f32, 5>(
        0.227027,
        0.1945946,
        0.1216216,
        0.054054,
        0.016216
    );

    var result = textureLoad(source_texture, clamp(pixel, vec2<i32>(0), maximum), 0).rgb
        * weights[0];

    for (var i = 1; i < 5; i++) {
        let offset = vec2<i32>(i, 0);

        let positive = clamp(pixel + offset, vec2<i32>(0), maximum);
        let negative = clamp(pixel - offset, vec2<i32>(0), maximum);

        result += textureLoad(source_texture, positive, 0).rgb * weights[i];
        result += textureLoad(source_texture, negative, 0).rgb * weights[i];
    }

    return vec4<f32>(result, 1.0);
}

// ------------------------------------------------
// 3. VERTICAL GAUSSIAN BLUR
// ------------------------------------------------

@fragment
fn fs_blur_v(
    in: VertexOutput
) -> @location(0) vec4<f32> {

    let size = textureDimensions(source_texture);
    let pixel = vec2<i32>(in.position.xy);
    let maximum = vec2<i32>(size) - vec2<i32>(1);

    let weights = array<f32, 5>(
        0.227027,
        0.1945946,
        0.1216216,
        0.054054,
        0.016216
    );

    var result = textureLoad(source_texture, clamp(pixel, vec2<i32>(0), maximum), 0).rgb
        * weights[0];

    for (var i = 1; i < 5; i++) {
        let offset = vec2<i32>(0, i);

        let positive = clamp(pixel + offset, vec2<i32>(0), maximum);
        let negative = clamp(pixel - offset, vec2<i32>(0), maximum);

        result += textureLoad(source_texture, positive, 0).rgb * weights[i];
        result += textureLoad(source_texture, negative, 0).rgb * weights[i];
    }

    return vec4<f32>(result, 1.0);
}

// ------------------------------------------------
// 4. BLOOM COMPOSITE + TONE MAPPING
// ------------------------------------------------

@group(1) @binding(0)
var bloom_texture: texture_2d<f32>;

@fragment
fn fs_composite(
    in: VertexOutput
) -> @location(0) vec4<f32> {

    let hdr_size = textureDimensions(source_texture);
    let bloom_size = textureDimensions(bloom_texture);

    let pixel = vec2<u32>(in.position.xy);

    let hdr_pixel = min(
        pixel,
        hdr_size - vec2<u32>(1u)
    );

    let p = in.position.xy * 0.5 - vec2<f32>(0.5);
    let f = fract(p);
    let i = vec2<i32>(floor(p));
    let lo = vec2<i32>(0);
    let hi = vec2<i32>(bloom_size) - vec2<i32>(1);

    let s00 = textureLoad(bloom_texture, clamp(i, lo, hi), 0).rgb;
    let s10 = textureLoad(bloom_texture, clamp(i + vec2<i32>(1, 0), lo, hi), 0).rgb;
    let s01 = textureLoad(bloom_texture, clamp(i + vec2<i32>(0, 1), lo, hi), 0).rgb;
    let s11 = textureLoad(bloom_texture, clamp(i + vec2<i32>(1, 1), lo, hi), 0).rgb;

    let bloom = mix(mix(s00, s10, f.x), mix(s01, s11, f.x), f.y);

    let hdr = textureLoad(source_texture, hdr_pixel, 0).rgb;
    
    // Bloom intensity. We'll tune this after testing.
    let combined = hdr + bloom * 0.35;

    // ACES-inspired tone mapping.
    let a = 2.51;
    let b = 0.03;
    let c = 2.43;
    let d = 0.59;
    let e = 0.14;

    let mapped = clamp(
        (combined * (a * combined + b)) /
        (combined * (c * combined + d) + e),
        vec3<f32>(0.0),
        vec3<f32>(1.0)
    );

    // Vignette: darken towards the corners.
    let uv = in.position.xy / vec2<f32>(hdr_size);
    let vignette = 1.0 - 0.4 * smoothstep(0.35, 0.75, distance(uv, vec2<f32>(0.5)));

    // Dither: invisible noise that breaks up banding.
    let noise = fract(52.9829189 * fract(dot(in.position.xy,
        vec2<f32>(0.06711056, 0.00583715)))) - 0.5;
    let graded = max(sqrt(mapped * vignette) + noise / 255.0, vec3<f32>(0.0));

    return vec4<f32>(graded * graded, 1.0);
}
