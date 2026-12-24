
@group(0) @binding(0)
var hdr_texture: texture_2d<f32>;

struct VertexOutput {
    @builtin(position) position: vec4<f32>,
};

@vertex
fn vs_main(
    @builtin(vertex_index) vertex_index: u32
) -> VertexOutput {

    // Fullscreen triangle.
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

@fragment
fn fs_main(
    in: VertexOutput
) -> @location(0) vec4<f32> {

    // Read the HDR pixel corresponding to this screen pixel.
    let pixel = vec2<i32>(in.position.xy);

    let hdr = textureLoad(
        hdr_texture,
        pixel,
        0
    ).rgb;

    // ACES-inspired tone mapping.
    let a = 2.51;
    let b = 0.03;
    let c = 2.43;
    let d = 0.59;
    let e = 0.14;

    let mapped = clamp(
        (hdr * (a * hdr + b)) /
        (hdr * (c * hdr + d) + e),
        vec3<f32>(0.0),
        vec3<f32>(1.0)
    );

    return vec4<f32>(mapped, 1.0);
}
